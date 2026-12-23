import AppKit
import SwiftUI
import NookCore

enum SettingsKey {
    static let mode = "nookMode"
    static let model = "modelId"
    static let claudePath = "claudePath"
    static let hookPort = "hookPort"
    static let sleepAfter = "sleepAfter"
    static let mascotEnabled = "mascotEnabled"
    static let mascotSize = "mascotSize"
    static let desktopWatcher = "desktopWatcher"
    /// Show the Claude desktop app's own permission prompts in the notch (read through Accessibility).
    static let desktopPermissions = "desktopPermissions"
    /// "web" (claude.ai, your account) or "code" (Claude Code CLI).
    static let chatKind = "chatKind"
    static let googleClientID = "googleClientID"
    /// How far little Claude wanders past the notch edges, in points.
    static let mascotRoam = "mascotRoam"
    static let showMenuBarIcon = "showMenuBarIcon"
    /// Which calendars the Box shows: "all", "apple" or "google".
    static let calendarSource = "calendarSource"
    /// Code chat reasoning effort: "" (Default), "low", "medium", "high", "xhigh" or "max".
    static let chatEffort = "chatEffort"
    /// The hook set we last offered to update an outdated install to (asked once per version).
    static let hooksUpdateOffered = "hooksUpdateOffered"
    /// Look for new releases on GitHub and install them.
    static let autoUpdate = "autoUpdate"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            mode: NookMode.claude.rawValue,
            hookPort: 47823,
            sleepAfter: 45.0,
            mascotEnabled: true,
            mascotSize: 2.0,
            desktopWatcher: false,
            desktopPermissions: true,
            chatKind: ChatKind.code.rawValue,
            mascotRoam: 300.0,
            showMenuBarIcon: true,
            calendarSource: "all",
            chatEffort: "",
            autoUpdate: true,
        ])
    }
}

enum NookMode: String, CaseIterable {
    case claude, box
}

/// Which chat the Claude tab shows.
enum ChatKind: String, CaseIterable {
    /// claude.ai in a web view: your account, memories and projects.
    case web
    /// Claude Code CLI (`claude --print`).
    case code
}

struct HUDEvent: Equatable {
    enum Kind { case volume, brightness }
    var kind: Kind
    var value: Float
    var muted = false
    var id = UUID()
}

/// What the closed notch shows, most important first.
enum CollapsedContent: Equatable {
    case none
    case hud(HUDEvent)
    case charging
    case activity
}

/// A Claude Code tool call waiting for approve / deny in the notch.
struct PendingPermission: Identifiable {
    let id: UUID
    let info: PermissionRequestInfo
    let respond: (PermissionDecision) -> Void
    let receivedAt: Date
    /// Asked by the notch's own Code chat, which has no terminal to fall back to.
    var fromNotchChat = false
    /// A prompt the Claude desktop app shows itself; answering presses its button there.
    var fromDesktopApp = false
    /// Which of the app's buttons exist (desktop-app prompts only).
    var appHasAllow = true
    var appHasAlways = false
    /// The app's own text of its "always" button.
    var appAlwaysLabel: String?

    var showsAllow: Bool { fromDesktopApp ? appHasAllow : true }
    var showsAlways: Bool { fromDesktopApp ? appHasAlways : info.hasAlwaysOption }
}

/// Everything the app knows, in one place.
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var mode: NookMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: SettingsKey.mode) }
    }
    @Published private(set) var activity: Activity = .idle
    @Published private(set) var activityDetail: String?
    @Published private(set) var busySince: Date?
    @Published private(set) var sessions: [SessionInfo] = []
    @Published private(set) var hud: HUDEvent?
    @Published private(set) var charging = false
    @Published private(set) var focus = FocusTimer()
    @Published private(set) var hooksInstalled = false
    /// Hooks from an older version (no approve / deny in the notch) or for another port.
    @Published private(set) var hooksNeedUpdate = false
    /// Permission requests from Claude Code, oldest first. The notch shows the first one.
    @Published private(set) var permissions: [PendingPermission] = []
    @Published var chatKind: ChatKind {
        didSet { UserDefaults.standard.set(chatKind.rawValue, forKey: SettingsKey.chatKind) }
    }
    /// Last time you typed into either chat (little Claude watches).
    @Published private(set) var lastTyping: Date?

    let chat = ChatModel()
    let stats = SystemStatsMonitor()
    let battery = BatteryMonitor()
    let calendar = CalendarModel()
    let mascot = MascotController()
    private(set) var notch: NotchController!

    private var tracker = ActivityTracker()
    private let hookServer = HookServer()
    private let desktopWatcher = ClaudeDesktopWatcher()
    private let volume = VolumeMonitor()
    private let brightness = BrightnessMonitor()
    private var tickTimer: Timer?
    private var hudClear: DispatchWorkItem?
    private var chargingClear: DispatchWorkItem?
    private var defaultsObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var appliedPort = 0
    /// When the first permission request became the one on screen (guards against double clicks).
    private var permissionShownAt = Date.distantPast
    /// Unanswered requests go back to the terminal after this long (the hook gives up at 10 min).
    private let permissionTimeout: TimeInterval = 300
    /// When the last hook request came in: a Claude app prompt seen at the same time is the same request.
    private var lastHookPermissionAt: Date?
    /// The last hook request you answered, while the app may still be showing it.
    private var lastHookAnswer: (info: PermissionRequestInfo, at: Date)?
    /// App prompts with a card in the notch.
    private var appPrompts: [UUID: ClaudeAppPrompt] = [:]
    /// App prompts that a hook request already asks about: no second card for them.
    private var shadowedPrompts: [ClaudeAppPrompt] = []
    /// How long the app gets to take its own prompt away after the hook was answered.
    private let shadowGrace: TimeInterval = 3

    private init() {
        SettingsKey.registerDefaults()
        mode = NookMode(rawValue: UserDefaults.standard.string(forKey: SettingsKey.mode) ?? "") ?? .claude
        chatKind = ChatKind(rawValue: UserDefaults.standard.string(forKey: SettingsKey.chatKind) ?? "") ?? .code
    }

    /// Call on every keystroke in a chat.
    func noteTyping() {
        lastTyping = Date()
    }

    /// claude.ai in the notch started or stopped answering.
    func setWebChatBusy(_ busy: Bool) {
        tracker.setBusy(.webChat, busy, detail: "Claude", at: Date())
        refresh()
    }

    /// True while you typed in the last ~1.5 s.
    var isTyping: Bool {
        guard let lastTyping else { return false }
        return Date().timeIntervalSince(lastTyping) < 1.5
    }

    var hookPort: Int { UserDefaults.standard.integer(forKey: SettingsKey.hookPort) }

    func start() {
        let chatRoot = ClaudeCLIClient.chatDirectory.deletingLastPathComponent().path
        tracker.ignoredCwdPrefixes = [chatRoot, (chatRoot as NSString).resolvingSymlinksInPath]

        notch = NotchController(model: self)

        chat.onBusyChanged = { [weak self] busy, label in
            guard let self else { return }
            self.tracker.setBusy(.notchChat, busy, detail: label, at: Date())
            self.refresh()
        }

        hookServer.onEvent = { [weak self] event in
            guard let self else { return }
            self.tracker.apply(event, at: Date())
            self.refresh()
        }

        hookServer.onPermission = { [weak self] id, info, respond in
            guard let self else {
                respond(.passToTerminal)
                return
            }
            self.receivePermission(id, info, respond)
        }
        hookServer.onPermissionGone = { [weak self] id in self?.removePermission(id) }

        desktopWatcher.onChange = { [weak self] busy in
            guard let self else { return }
            self.tracker.setBusy(.desktopApp, busy, detail: "Claude app", at: Date())
            self.refresh()
        }
        desktopWatcher.onPrompt = { [weak self] event in
            guard let self else { return }
            switch event {
            case .appeared(let prompt): self.receiveAppPrompt(prompt)
            case .gone(let id):
                self.shadowedPrompts.removeAll { $0.id == id }
                self.removePermission(id)
            }
        }

        battery.onPluggedIn = { [weak self] in self?.flashCharging() }
        battery.start()

        volume.onChange = { [weak self] value, muted in
            self?.showHUD(HUDEvent(kind: .volume, value: value, muted: muted))
        }
        volume.start()
        brightness.onChange = { [weak self] value in
            self?.showHUD(HUDEvent(kind: .brightness, value: value))
        }
        brightness.start(displayID: NotchGeometry.detect().displayID)

        mascot.activityProvider = { [weak self] in self?.activity ?? .idle }
        mascot.obstacleProvider = { [weak self] in self?.notchObstacle() }
        mascot.attentionProvider = { [weak self] in
            guard let self, let notch = self.notch, notch.state.isOpen, self.mode == .claude else { return .none }
            return .chat(typing: self.isTyping)
        }

        applySettings()
        recheckHooks()
        offerHookUpdateIfNeeded()

        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.applySettings() }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let geometry = NotchGeometry.detect()
            self.notch.relayout(geometry)
            self.mascot.relayout(geometry)
        }
    }

    // MARK: Settings

    func applySettings() {
        let defaults = UserDefaults.standard
        tracker.sleepAfter = max(5, defaults.double(forKey: SettingsKey.sleepAfter))

        let size = CGFloat(defaults.double(forKey: SettingsKey.mascotSize))
        if mascot.pixel != size { mascot.pixel = min(4, max(1, size)) }
        if defaults.bool(forKey: SettingsKey.mascotEnabled) {
            if !mascot.isRunning { mascot.start() }
        } else if mascot.isRunning {
            mascot.stop()
        }

        let watchBusy = defaults.bool(forKey: SettingsKey.desktopWatcher)
        let watchPrompts = defaults.bool(forKey: SettingsKey.desktopPermissions)
        desktopWatcher.configure(busy: watchBusy, prompts: watchPrompts)
        if watchBusy || watchPrompts {
            desktopWatcher.start()
        } else {
            desktopWatcher.stop()
        }

        let port = hookPort
        if port != appliedPort, port > 0, port < 65_536 {
            appliedPort = port
            hookServer.start(port: UInt16(port))
        }
    }

    var hookServerError: String? { hookServer.lastError }

    func installHooks() {
        HookInstaller.install(port: hookPort)
        recheckHooks()
    }

    func uninstallHooks() {
        HookInstaller.uninstall()
        recheckHooks()
    }

    func recheckHooks() {
        let installed = HookInstaller.isInstalled()
        let needsUpdate = installed && !HookInstaller.isCurrent(port: hookPort)
        if installed != hooksInstalled { hooksInstalled = installed }
        if needsUpdate != hooksNeedUpdate { hooksNeedUpdate = needsUpdate }
    }

    /// Hooks from an older version miss events other sessions need (their permission requests, background
    /// work), and only Settings says so. Offer the update once per hook version; the installer still asks.
    private func offerHookUpdateIfNeeded() {
        guard hooksInstalled, hooksNeedUpdate else { return }
        let port = hookPort
        let signature = HookSettingsMerger.events.map { $0.name }.joined(separator: ",") + "|"
            + HookSettingsMerger.command(port: port) + "|" + HookSettingsMerger.permissionCommand(port: port)
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: SettingsKey.hooksUpdateOffered) != signature else { return }
        defaults.set(signature, forKey: SettingsKey.hooksUpdateOffered)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.hooksNeedUpdate else { return }
            self.installHooks()
        }
    }

    /// True while restarting wouldn't interrupt or lose anything (the notch chat isn't saved anywhere).
    var canRestartUnnoticed: Bool {
        (activity == .idle || activity == .sleeping) && permissions.isEmpty && focus.phase == .off
            && !notch.state.isOpen && !SettingsWindowController.shared.isVisible
            && !chat.isStreaming && chat.messages.isEmpty && chat.input.isEmpty && chat.pendingAttachments.isEmpty
            && Date().timeIntervalSince(lastTyping ?? .distantPast) > 600
    }

    // MARK: Permission requests

    private func receivePermission(_ id: UUID, _ info: PermissionRequestInfo,
                                   _ respond: @escaping (PermissionDecision) -> Void) {
        // The notch chat's own CLI runs have no terminal: they're answered here or denied.
        let fromNotchChat = info.cwd.map { cwd in
            tracker.ignoredCwdPrefixes.contains { !$0.isEmpty && cwd.hasPrefix($0) }
        } ?? false
        lastHookPermissionAt = Date()
        if info.prefersTerminal {
            respond(fromNotchChat ? .deny : .passToTerminal)
            return
        }
        // The app's prompt was found first: the hook's card takes over, its answer is the reliable one.
        for card in permissions where card.fromDesktopApp && covers(info, card) {
            guard let prompt = appPrompts.removeValue(forKey: card.id) else { continue }
            permissions.removeAll { $0.id == card.id }
            shadowedPrompts.append(prompt)
        }
        if permissions.isEmpty { permissionShownAt = Date() }
        permissions.append(PendingPermission(id: id, info: info, respond: respond, receivedAt: Date(),
                                             fromNotchChat: fromNotchChat))
        tracker.apply(HookEvent(kind: .permissionRequest(nil), sessionId: info.sessionId, cwd: info.cwd, agentId: info.agentId), at: Date())
        refresh()
        notch.showPermissions()
        DispatchQueue.main.asyncAfter(deadline: .now() + permissionTimeout) { [weak self] in
            // Nobody answered: let Claude Code ask in the terminal instead (the notch chat has none).
            self?.answerPermission(id, fromNotchChat ? .deny : .passToTerminal, force: true)
        }
    }

    /// Whether this hook request and an app card are the same request.
    private func covers(_ hook: PermissionRequestInfo, _ card: PendingPermission) -> Bool {
        DesktopPermission.asksTheSame(card.info, hook)
            || (DesktopPermission.mayAskTheSame(card.info, hook) && Date().timeIntervalSince(card.receivedAt) < 5)
    }

    /// The Claude desktop app shows its own permission prompt. When our hook asks about the same thing,
    /// the hook's card is enough: a second one would look as if the first Allow did nothing.
    private func receiveAppPrompt(_ prompt: ClaudeAppPrompt) {
        let pendingHooks = permissions.filter { !$0.fromDesktopApp }
        let waiting = pendingHooks.contains { DesktopPermission.mayAskTheSame(prompt.info, $0.info) }
        let answered = lastHookAnswer.map {
            Date().timeIntervalSince($0.at) < shadowGrace && DesktopPermission.mayAskTheSame(prompt.info, $0.info)
        } ?? false
        if waiting || answered
            || DesktopPermission.isDuplicate(promptSeenAt: prompt.firstSeen, lastHookRequestAt: lastHookPermissionAt) {
            shadowedPrompts.append(prompt)
            // With a hook card still open, its answer settles this one.
            if pendingHooks.isEmpty { settleShadowsLater() }
            return
        }
        showAppPrompt(prompt)
    }

    private func settleShadowsLater(answer: (info: PermissionRequestInfo, decision: PermissionDecision)? = nil) {
        guard !shadowedPrompts.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + shadowGrace) { [weak self] in self?.settleShadows(answer) }
    }

    /// A hook request is done, so the app's prompt for it should be gone. One that is still there either
    /// didn't take the hook's answer (press its button), or was about something else (show it).
    private func settleShadows(_ answer: (info: PermissionRequestInfo, decision: PermissionDecision)?) {
        let pendingHooks = permissions.filter { !$0.fromDesktopApp }
        for prompt in shadowedPrompts
        where !pendingHooks.contains(where: { DesktopPermission.mayAskTheSame(prompt.info, $0.info) }) {
            shadowedPrompts.removeAll { $0.id == prompt.id }
            // You chose to answer in the app: don't bring the card back.
            if let answer, answer.decision == .passToTerminal,
               DesktopPermission.mayAskTheSame(prompt.info, answer.info) { continue }
            guard let answer, DesktopPermission.asksTheSame(prompt.info, answer.info) else {
                showAppPrompt(prompt)
                continue
            }
            switch answer.decision {
            case .allow:
                desktopWatcher.press(prompt, .allow)
            case .allowAlways:
                desktopWatcher.press(prompt, prompt.alwaysButton != nil ? .allowAlways : .allow)
            case .deny:
                desktopWatcher.press(prompt, .deny)
            case .answer, .passToTerminal:
                break // you're answering it in the app
            }
        }
    }

    /// The card's buttons press the app's; nothing is pressed when you answer in the app or it times out.
    private func showAppPrompt(_ prompt: ClaudeAppPrompt) {
        guard !permissions.contains(where: { $0.id == prompt.id }) else { return }
        let watcher = desktopWatcher
        var pending = PendingPermission(id: prompt.id, info: prompt.info, respond: { decision in
            switch decision {
            case .allow: watcher.press(prompt, .allow)
            case .allowAlways: watcher.press(prompt, .allowAlways)
            case .deny: watcher.press(prompt, .deny)
            case .answer, .passToTerminal: break // answered in the app (or timed out): leave it to the app
            }
        }, receivedAt: Date())
        pending.fromDesktopApp = true
        pending.appHasAllow = prompt.allowButton != nil
        pending.appHasAlways = prompt.alwaysButton != nil
        pending.appAlwaysLabel = prompt.alwaysLabel
        if permissions.isEmpty { permissionShownAt = Date() }
        permissions.append(pending)
        appPrompts[prompt.id] = prompt
        notch.showPermissions()
        let id = prompt.id
        DispatchQueue.main.asyncAfter(deadline: .now() + permissionTimeout) { [weak self] in
            // Just drop the card; the prompt stays in the app.
            self?.answerPermission(id, .passToTerminal, force: true)
        }
    }

    /// Answers a request from the notch. Ignores clicks that land right after a new request
    /// slid under the cursor, so a double click can't approve the next one by accident.
    func answerPermission(_ id: UUID, _ decision: PermissionDecision, force: Bool = false) {
        guard let index = permissions.firstIndex(where: { $0.id == id }) else { return }
        if !force && index == 0 && Date().timeIntervalSince(permissionShownAt) < 0.4 { return }
        let pending = permissions.remove(at: index)
        if index == 0 { permissionShownAt = Date() }
        appPrompts[id] = nil
        pending.respond(decision)

        let info = pending.info
        if !pending.fromDesktopApp {
            lastHookAnswer = (info: info, at: Date())
            settleShadowsLater(answer: (info: info, decision: decision))
        }
        // App prompts have no Claude Code session to update (their busy state comes from the watcher).
        let trackedDecision: PermissionDecision = pending.fromDesktopApp ? .passToTerminal : decision
        switch trackedDecision {
        case .allow, .allowAlways, .answer:
            tracker.apply(HookEvent(kind: .permissionAnswered(info.toolName), sessionId: info.sessionId, cwd: info.cwd, agentId: info.agentId), at: Date())
        case .deny:
            // The tool won't run (no PostToolUse), and Claude carries on with the refusal.
            tracker.apply(HookEvent(kind: .toolFinished(info.toolName), sessionId: info.sessionId, cwd: info.cwd, agentId: info.agentId), at: Date())
        case .passToTerminal:
            break // Still waiting, now in the terminal.
        }
        refresh()
        if permissions.isEmpty { notch.permissionsFinished() }
    }

    /// The hook went away by itself (stopped in the terminal, or answered there), or the Claude app's
    /// prompt left its window.
    private func removePermission(_ id: UUID) {
        guard let index = permissions.firstIndex(where: { $0.id == id }) else { return }
        let removed = permissions.remove(at: index)
        if index == 0 { permissionShownAt = Date() }
        appPrompts[id] = nil
        // Answered somewhere else: leave the app's prompt for it alone.
        if !removed.fromDesktopApp { settleShadowsLater(answer: (info: removed.info, decision: .passToTerminal)) }
        if permissions.isEmpty { notch.permissionsFinished() }
    }

    // MARK: Live state

    private var tickCount = 0

    private func tick() {
        tickCount += 1
        let now = Date()
        if tickCount % 40 == 0 { tracker.prune(at: now) }
        if focus.phase != .off {
            var timer = focus
            if timer.tick(at: now) {
                focus = timer
                applyFocusPhase()
            } else if tickCount % 4 == 0 {
                objectWillChange.send() // countdown text
            }
        }
        refresh()
    }

    private func refresh() {
        let now = Date()
        let newActivity = tracker.activity(at: now)
        let newDetail = tracker.detail(at: now)
        let newSince = tracker.busySince(at: now)
        let newSessions = tracker.sortedSessions()
        if newActivity != activity { activity = newActivity }
        if newDetail != activityDetail { activityDetail = newDetail }
        if newSince != busySince { busySince = newSince }
        if newSessions != sessions { sessions = newSessions }
    }

    /// The part of the top edge the notch panel covers right now (screen x, from the left edge).
    /// Matches the shapes NotchRootView draws.
    private func notchObstacle() -> ClosedRange<Double>? {
        guard let notch else { return nil }
        let geometry = notch.state.geometry
        let rect = geometry.notchRect
        let originX = Double(geometry.screenFrame.minX)
        let center = Double(rect.midX) - originX
        let halfWidth: Double
        if notch.state.isOpen {
            halfWidth = Double(notch.openSize.width) / 2
        } else if notch.state.peeking {
            halfWidth = Double(NotchSizes.peek(notch: rect.size).width) / 2
        } else {
            switch collapsed {
            case .activity:
                // One wing, on the left; the right side stays at the notch.
                return (Double(rect.minX - NotchSizes.wing - NotchSizes.ear) - originX)...(Double(rect.maxX + NotchSizes.collapsedEar) - originX)
            case .hud, .charging:
                halfWidth = Double(rect.width) / 2 + Double(NotchSizes.wing + NotchSizes.ear)
            case .none:
                guard geometry.hasNotch else { return nil }
                halfWidth = Double(rect.width) / 2
            }
        }
        return (center - halfWidth)...(center + halfWidth)
    }

    var collapsed: CollapsedContent {
        if let hud { return .hud(hud) }
        if charging { return .charging }
        // With little Claude on screen, he is the live activity: the notch keeps its shape.
        if (activity == .thinking || activity == .waiting) && !mascot.isRunning { return .activity }
        return .none
    }

    private func showHUD(_ event: HUDEvent) {
        hud = event
        hudClear?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hud = nil }
        hudClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    private func flashCharging() {
        charging = true
        tracker.poke(at: Date())
        chargingClear?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.charging = false }
        chargingClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    // MARK: Focus timer

    func toggleFocus() {
        if focus.phase == .off {
            focus.start(at: Date())
        } else {
            focus.stop()
        }
        applyFocusPhase()
    }

    private func applyFocusPhase() {
        let now = Date()
        switch focus.phase {
        case .off:
            tracker.setBusy(.focusTimer, false, at: now)
            tracker.forceSleep = false
        case .focus:
            tracker.forceSleep = false
            tracker.setBusy(.focusTimer, true, detail: "Focus", at: now)
        case .rest:
            tracker.setBusy(.focusTimer, false, at: now)
            tracker.forceSleep = true
            NSSound(named: "Glass")?.play()
        }
        refresh()
    }

    // MARK: Actions

    func askAboutClipboard() {
        guard var text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            NSSound.beep()
            return
        }
        if text.count > 6000 { text = String(text.prefix(6000)) + "\n…" }
        mode = .claude
        chat.prefill("Can you help me with this?\n\n\(text)")
        notch.open(focusInput: true)
    }

    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)
        if service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
        } else {
            NSSound.beep()
        }
    }

    func pickFilesForAirDrop() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "AirDrop"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { airDrop(panel.urls) }
    }
}
