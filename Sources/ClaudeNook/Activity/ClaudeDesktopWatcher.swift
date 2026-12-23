import AppKit
import ApplicationServices
import NookCore

/// Experimental: tells whether the Claude desktop app is generating a reply, by looking for its
/// "Stop" button through the Accessibility API. Needs Accessibility permission and may break when
/// the app's interface changes. Keeps showing "busy" while the app's window is on another desktop or
/// closed, and while a busy view (a Code session, a chat) is off screen because you switched to another.
final class ClaudeDesktopWatcher {
    static let bundleIDs = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]

    var onChange: ((Bool) -> Void)?
    /// A permission prompt in the app appeared or went away (called on the main queue).
    var onPrompt: ((ClaudeAppPromptEvent) -> Void)?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "claudenook.desktop-watcher", qos: .utility)
    private var lastBusy = false
    private var primed = Set<pid_t>()
    /// Two misses in a row before going idle; keeps the last state while the window is on another Space,
    /// closed, or showing another view than the busy one.
    private var filter = DesktopBusyFilter()
    /// The composer: the container the stop (or send) button was last found in. Searched first, so
    /// most polls don't have to walk the whole conversation.
    private var anchor: AXUIElement?
    private var pollCount = 0
    /// A send button seen during the last full search (to find the composer while idle).
    private var sendButton: AXUIElement?
    /// What to watch for: the stop button (busy), permission prompts, or both. Only touched on `queue`.
    private var watchBusy = true
    private var watchPrompts = false
    private var promptPolls = 0
    private var promptDebounce = DesktopPermissionDebounce()
    /// The prompt reported to the app, and one seen once but not confirmed yet.
    private var shownPrompt: ClaudeAppPrompt?
    private var candidatePrompt: ClaudeAppPrompt?
    /// A little above where the last prompt was found: searched first.
    private var promptAnchor: AXUIElement?
    private var loggedShapes = Set<String>()

    /// Roles whose children never hold a button worth finding; skipping them keeps long
    /// conversations (thousands of text nodes) inside the search budget.
    private static let leafRoles: Set<String> = [
        kAXStaticTextRole as String, kAXImageRole as String, kAXTextAreaRole as String,
        kAXTextFieldRole as String, "AXLink", "AXHeading",
    ]

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Choose what to watch; `start()` / `stop()` still turn the polling on and off.
    func configure(busy: Bool, prompts: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.watchBusy && !busy {
                self.anchor = nil
                self.sendButton = nil
                self.observe(.gone)
            }
            if self.watchPrompts && !prompts { self.clearPrompt() }
            self.watchBusy = busy
            self.watchPrompts = prompts
        }
    }

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1.5, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.async { [weak self] in
            guard let self else { return }
            self.anchor = nil
            self.sendButton = nil
            self.observe(.gone)
            self.clearPrompt()
        }
    }

    private func poll() {
        guard AXIsProcessTrusted(),
              let app = Self.bundleIDs.lazy.compactMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }).first
        else {
            anchor = nil
            observe(.gone)
            clearPrompt()
            return
        }
        let pid = app.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        if !primed.contains(pid) {
            // Electron apps only build their accessibility tree when asked to.
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            primed.insert(pid)
        }

        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
        let windows = (value as? [AnyObject])?.map { $0 as! AXUIElement } ?? []
        if windows.isEmpty {
            // kAXWindows only lists windows on the current Space: after switching desktops (or with
            // the app fullscreen elsewhere) it's empty although the app keeps working. A closed window
            // doesn't stop a running Code session either. Keep the last state until we can look again.
            if watchPrompts { checkPrompt(windows: []) }
            if watchBusy { observe(.hidden) }
            return
        }

        if watchPrompts { checkPrompt(windows: windows) }
        guard watchBusy else { return }

        // Fast path: the stop button appears where the send button was. Still walk the whole
        // window every few polls in case it shows up somewhere else.
        pollCount += 1
        if let anchor, string(anchor, kAXRoleAttribute as String) != nil {
            var budget = 600
            if let button = findStop(anchor, depth: 0, budget: &budget) {
                observe(.busy, views: viewKey(of: button).map { [$0] } ?? [])
                return
            }
            if pollCount % 4 != 0 {
                observe(.idle, views: visibleViews(near: anchor, windows: windows))
                return
            }
        }
        var budget = 8000
        sendButton = nil
        for window in windows {
            if let button = findStop(window, depth: 0, budget: &budget) {
                anchor = composer(around: button)
                observe(.busy, views: viewKey(of: button).map { [$0] } ?? [])
                return
            }
        }
        if let sendButton { anchor = composer(around: sendButton) }
        sendButton = nil
        let shown = anchor.flatMap { string($0, kAXRoleAttribute as String) != nil ? $0 : nil }
        observe(.idle, views: visibleViews(near: shown, windows: windows))
    }

    /// Every view on screen: the composer's page, plus each page (web area) in the windows, found
    /// breadth-first a few levels below the window without walking into them.
    private func visibleViews(near anchor: AXUIElement?, windows: [AXUIElement]) -> [String] {
        var keys: [String] = []
        if let key = viewKey(of: anchor) { keys.append(key) }
        var queue = windows
        var budget = 400
        while !queue.isEmpty, budget > 0 {
            let element = queue.removeFirst()
            budget -= 1
            guard let role = string(element, kAXRoleAttribute as String) else { continue }
            if role == "AXWebArea" {
                if let url = pageURL(element), let key = DesktopBusyFilter.viewKey(forURL: url), !keys.contains(key) {
                    keys.append(key)
                }
                continue
            }
            if Self.leafRoles.contains(role) || role == (kAXButtonRole as String) { continue }
            queue += children(of: element, attribute: kAXChildrenAttribute as String)
        }
        return keys
    }

    /// Which part of the app (the chats, the Code tab, ...) an element is in, from the URL of the page
    /// around it. nil when it can't be told; the filter then just counts misses.
    private func viewKey(of element: AXUIElement?) -> String? {
        var node = element
        var steps = 0
        while let current = node, steps < 80 {
            if string(current, kAXRoleAttribute as String) == "AXWebArea" {
                guard let url = pageURL(current) else { return nil }
                return DesktopBusyFilter.viewKey(forURL: url)
            }
            node = parent(of: current)
            steps += 1
        }
        return nil
    }

    private func pageURL(_ webArea: AXUIElement) -> String? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(webArea, "AXURL" as CFString, &value) == .success, let value {
            if CFGetTypeID(value) == CFURLGetTypeID() {
                return CFURLGetString((value as! CFURL)) as String
            }
            if let text = value as? String, !text.isEmpty { return text }
        }
        if let document = string(webArea, "AXDocument"), !document.isEmpty { return document }
        return nil
    }

    private func composer(around button: AXUIElement) -> AXUIElement? {
        guard let parent = parent(of: button) else { return nil }
        return self.parent(of: parent) ?? parent
    }

    private static func isSendLabel(_ label: String) -> Bool {
        let lower = label.lowercased()
        return ["send", "senden", "envoyer", "enviar", "invia"].contains { lower.hasPrefix($0) }
    }

    /// Depth-first, last child first: the composer (and its stop button) sits at the end of the
    /// window, after the whole conversation.
    private func findStop(_ element: AXUIElement, depth: Int, budget: inout Int) -> AXUIElement? {
        guard budget > 0, depth < 80 else { return nil }
        budget -= 1
        guard let role = string(element, kAXRoleAttribute as String) else { return nil }
        if role == (kAXButtonRole as String) {
            let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
                .compactMap { string(element, $0 as String) }
                .joined(separator: " ")
            if StopButtonLabel.matches(label) { return element }
            if sendButton == nil, Self.isSendLabel(label) { sendButton = element }
            return nil
        }
        if Self.leafRoles.contains(role) { return nil }
        for child in children(of: element, attribute: kAXChildrenAttribute as String).reversed() {
            if let hit = findStop(child, depth: depth + 1, budget: &budget) { return hit }
        }
        return nil
    }

    private func parent(of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func children(of element: AXUIElement, attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let array = value as? [AnyObject] else { return [] }
        return array.map { $0 as! AXUIElement }
    }

    private func observe(_ observation: DesktopBusyFilter.Observation, views: [String] = []) {
        report(filter.observe(observation, views: views, at: Date()))
    }

    private func report(_ busy: Bool) {
        guard busy != lastBusy else { return }
        lastBusy = busy
        DispatchQueue.main.async { [weak self] in self?.onChange?(busy) }
    }
}

// MARK: - Permission prompts

/// A permission prompt the Claude app shows in its own window (it doesn't always run the
/// `PermissionRequest` hook), found through Accessibility. Answering it presses the app's button.
final class ClaudeAppPrompt {
    let id = UUID()
    let info: PermissionRequestInfo
    /// Buttons plus what it asks about: tells this prompt from the next one.
    let signature: String
    /// The first poll that saw it, before it was confirmed.
    fileprivate(set) var firstSeen = Date()
    let allowButton: AXUIElement?
    let alwaysButton: AXUIElement?
    let denyButton: AXUIElement
    /// The app's own text of its "always" button, e.g. "Allow for this session".
    let alwaysLabel: String?
    /// Every allow / deny button of the prompt (document order), and where its texts were read.
    fileprivate let buttons: [AXUIElement]
    fileprivate let textRoot: AXUIElement
    fileprivate let texts: [String]

    fileprivate init(info: PermissionRequestInfo, signature: String, allowButton: AXUIElement?,
                     alwaysButton: AXUIElement?, denyButton: AXUIElement, alwaysLabel: String?,
                     buttons: [AXUIElement], textRoot: AXUIElement, texts: [String]) {
        self.info = info
        self.signature = signature
        self.allowButton = allowButton
        self.alwaysButton = alwaysButton
        self.denyButton = denyButton
        self.alwaysLabel = alwaysLabel
        self.buttons = buttons
        self.textRoot = textRoot
        self.texts = texts
    }
}

extension ClaudeAppPrompt {
    fileprivate func button(for kind: PermissionButtonKind) -> AXUIElement? {
        switch kind {
        case .allow: return allowButton
        case .allowAlways: return alwaysButton
        case .deny: return denyButton
        case .other: return nil
        }
    }
}

enum ClaudeAppPromptEvent {
    case appeared(ClaudeAppPrompt)
    /// Answered in the app, replaced by another prompt, or the app went away.
    case gone(UUID)
}

private struct PromptButton {
    let element: AXUIElement
    let role: String
    let label: String
    let kind: PermissionButtonKind
}

private struct ButtonScan {
    var budget: Int
    /// Allow / deny-like buttons, in the order visited (last in the window first).
    var found: [PromptButton] = []
    var sinceFirst = 0
    var prompt: ClaudeAppPrompt?
}

extension ClaudeDesktopWatcher {
    private static let pressableRoles: Set<String> = [
        kAXButtonRole as String, kAXRadioButtonRole as String, kAXMenuItemRole as String,
    ]
    /// Nodes looked at after the first allow / deny-like button before deciding whether it's a prompt.
    private static let promptNeighbourhood = 250
    private static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/ClaudeNook/desktop-permission.log")
    private static let maxLogSize = 200_000

    /// Presses the app's button for `kind`, if the prompt is still the one the card showed, and checks
    /// that the prompt went away. Tries one way after another until it does; each step goes to the log.
    /// If none works (or the prompt changed), brings the app forward to answer there.
    func press(_ prompt: ClaudeAppPrompt, _ kind: PermissionButtonKind) {
        guard kind != .other else { return }
        queue.async { [weak self] in
            guard let self else { return }
            var log = ["\(Self.timestamp()) press \(kind) for \"\(prompt.info.title)\""]
            let done = self.runPress(prompt, kind, log: &log)
            self.appendLog(log.joined(separator: "\n") + "\n")
            guard !done else { return }
            DispatchQueue.main.async {
                NSSound.beep()
                _ = Self.claudeApp()?.activate()
            }
        }
    }

    private static func claudeApp() -> NSRunningApplication? {
        bundleIDs.lazy.compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }.first
    }

    /// The fallback chain. True once the prompt left the app's window.
    private func runPress(_ original: ClaudeAppPrompt, _ kind: PermissionButtonKind, log: inout [String]) -> Bool {
        guard AXIsProcessTrusted(), let app = Self.claudeApp() else {
            log.append("  failed: no Accessibility permission, or the Claude app isn't running")
            return false
        }
        let pid = app.processIdentifier
        let started = Date()
        var tried: [AXUIElement] = []
        var shown = original
        if currentSignature(of: original) != original.signature {
            let rebuilt: ClaudeAppPrompt
            switch search(for: original) {
            case .same(let found):
                rebuilt = found
            case .none:
                // Answered elsewhere (in the app, or by the hook): nothing left to do.
                log.append("  the prompt is already gone; nothing pressed")
                return true
            case .other:
                log.append("  failed: the prompt changed; nothing pressed")
                return false
            }
            log.append("  the prompt was rebuilt; using its new elements")
            shown = rebuilt
        }
        log.append("  buttons: " + shown.buttons.map { "\(role($0)) \"\(buttonLabel($0))\"" }.joined(separator: ", "))
        guard let first = shown.button(for: kind) else {
            log.append("  failed: the prompt has no \(kind) button")
            return false
        }
        var target = first
        log.append("  target: " + describe(target))
        let kindNow = DesktopPermission.classify(buttonLabel(target))
        guard kindNow == kind else {
            log.append("  failed: the target now reads as \(kindNow); nothing pressed")
            return false
        }

        /// Runs one step; true when the prompt is gone afterwards. Keeps `shown` up to date otherwise.
        func attempt(_ step: String, _ element: AXUIElement, action: String = kAXPressAction as String) -> Bool {
            tried.append(element)
            let result = AXUIElementPerformAction(element, action as CFString)
            // An action Chromium reports as failed may still have run: look anyway, briefly.
            let ran = result == .success || result == .cannotComplete
            guard let still = waitUntilGone(original, shown: shown, wait: ran ? 1.2 : 0.2) else {
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                log.append("  \(step): \(action) -> \(Self.name(result)); prompt gone. Done by this step (\(ms) ms)")
                return true
            }
            shown = still
            log.append("  \(step): \(action) -> \(Self.name(result)); prompt still there")
            return false
        }
        func wasTried(_ element: AXUIElement) -> Bool { tried.contains { CFEqual($0, element) } }

        // 1. AXPress on the matched element.
        if attempt("step 1 (press)", target) { return true }

        // 2. The nearest AXButton around it (it may be a text or group inside the real button, or the reverse).
        let nearby = nearbyButtons(of: target).filter { !wasTried($0) }
        if nearby.isEmpty { log.append("  step 2 (nearby button): none") }
        for element in nearby {
            log.append("  step 2 element: " + describe(element))
            if attempt("step 2 (nearby button)", element) { return true }
        }

        // 3. The button found afresh in the prompt as it is now, by its kind, not the stored reference.
        if let rebuilt = freshPrompt(like: original) {
            shown = rebuilt
            if let fresh = rebuilt.button(for: kind) {
                target = fresh
                if wasTried(fresh) {
                    log.append("  step 3 (found afresh): same element as before, skipped")
                } else {
                    log.append("  step 3 element: " + describe(fresh))
                    if attempt("step 3 (found afresh)", fresh) { return true }
                }
            } else {
                log.append("  step 3 (found afresh): the prompt has no \(kind) button now")
            }
        } else if waitUntilGone(original, shown: shown, wait: 0) == nil {
            log.append("  step 3 (found afresh): the prompt is gone. Done")
            return true
        } else {
            log.append("  step 3 (found afresh): not found by a fresh search")
        }

        // The prompt may have been rebuilt while waiting: go on with its current button.
        if let latest = shown.button(for: kind) { target = latest }

        // 4. AXConfirm, where the element offers it.
        if actions(of: target).contains(kAXConfirmAction as String) {
            if attempt("step 4 (confirm)", target, action: kAXConfirmAction as String) { return true }
        } else {
            log.append("  step 4 (confirm): not offered")
        }

        // 5. With the app in front: some buttons ignore presses while their window is in the background.
        let previous = bringToFront(pid: pid, element: target, log: &log)
        if attempt("step 5 (press, app in front)", target) {
            restoreFront(previous)
            return true
        }

        // 6. A real mouse click on the button's centre.
        if click(target, pid: pid, log: &log) {
            if waitUntilGone(original, shown: shown, wait: 1.2) == nil {
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                log.append("  step 6 (mouse click): prompt gone. Done by this step (\(ms) ms)")
                restoreFront(previous)
                return true
            }
            log.append("  step 6 (mouse click): prompt still there")
        }
        log.append("  failed: every step left the prompt in place; the app comes forward to answer there")
        return false
    }

    /// Waits up to `wait` seconds for the prompt to leave the window. nil once it's gone; else the
    /// prompt as it is still shown (its elements may have been rebuilt).
    private func waitUntilGone(_ original: ClaudeAppPrompt, shown: ClaudeAppPrompt,
                               wait: TimeInterval) -> ClaudeAppPrompt? {
        let deadline = Date().addingTimeInterval(wait)
        var current = shown
        while true {
            if currentSignature(of: current) != original.signature {
                // Its elements went away: gone, or rebuilt with the same buttons and texts.
                guard let rebuilt = freshPrompt(like: original) else { return nil }
                current = rebuilt
            }
            if Date() >= deadline { return current }
            usleep(100_000)
        }
    }

    private enum PromptSearch {
        case same(ClaudeAppPrompt)
        /// Another prompt is there, or the windows were too big to search completely.
        case other
        case none
    }

    private func freshPrompt(like prompt: ClaudeAppPrompt) -> ClaudeAppPrompt? {
        if case .same(let found) = search(for: prompt) { return found }
        return nil
    }

    /// Searches the app's windows for a prompt with the same buttons and texts as `prompt`.
    private func search(for prompt: ClaudeAppPrompt) -> PromptSearch {
        guard let app = Self.claudeApp() else { return .none }
        var roots: [AXUIElement] = []
        if let promptAnchor, string(promptAnchor, kAXRoleAttribute as String) != nil { roots.append(promptAnchor) }
        if let anchor, string(anchor, kAXRoleAttribute as String) != nil { roots.append(parent(of: anchor) ?? anchor) }
        for root in roots {
            var scan = ButtonScan(budget: 800)
            if let found = scanForPrompt(root, scan: &scan), found.signature == prompt.signature { return .same(found) }
        }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                      kAXWindowsAttribute as CFString, &value)
        let windows = (value as? [AnyObject])?.compactMap { item -> AXUIElement? in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        } ?? []
        var scan = ButtonScan(budget: 5000)
        for window in windows {
            if let found = scanForPrompt(window, scan: &scan) {
                return found.signature == prompt.signature ? .same(found) : .other
            }
            if scan.budget <= 0 { return .other }
        }
        return windows.isEmpty ? .other : .none
    }

    /// The nearest AXButton above the element (three levels) and below it (breadth-first).
    private func nearbyButtons(of element: AXUIElement) -> [AXUIElement] {
        let button = kAXButtonRole as String
        var list: [AXUIElement] = []
        var node = element
        for _ in 0..<3 {
            guard let up = parent(of: node) else { break }
            if role(up) == button { list.append(up); break }
            node = up
        }
        var pending = children(of: element, attribute: kAXChildrenAttribute as String)
        var budget = 40
        while !pending.isEmpty, budget > 0 {
            let child = pending.removeFirst()
            budget -= 1
            if role(child) == button { list.append(child); break }
            pending += children(of: child, attribute: kAXChildrenAttribute as String)
        }
        return list
    }

    /// Makes the Claude app frontmost (and raises the button's window). Returns the app that was in
    /// front before, if it had to change.
    private func bringToFront(pid: pid_t, element: AXUIElement, log: inout [String]) -> NSRunningApplication? {
        func frontPid() -> pid_t? {
            DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        }
        guard frontPid() != pid else {
            log.append("  the Claude app is already in front")
            return nil
        }
        let previous = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication }
        DispatchQueue.main.sync { _ = NSRunningApplication(processIdentifier: pid)?.activate() }
        // Activation can be refused to an app that isn't active itself; Accessibility can still do it.
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value) == .success, let value,
           CFGetTypeID(value) == AXUIElementGetTypeID() {
            AXUIElementPerformAction(value as! AXUIElement, kAXRaiseAction as CFString)
        }
        usleep(400_000)
        log.append("  brought the Claude app to the front (\(frontPid() == pid ? "it is" : "it still isn't"))")
        return previous
    }

    /// Gives the front back to the app that had it before `bringToFront`.
    private func restoreFront(_ previous: NSRunningApplication?) {
        guard let previous, !previous.isTerminated else { return }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(previous.processIdentifier),
                                     kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// Clicks the middle of the element with the mouse, then puts the cursor back. Only when the
    /// element is what the app shows at that point (on screen, not covered). True once clicked.
    private func click(_ element: AXUIElement, pid: pid_t, log: inout [String]) -> Bool {
        if actions(of: element).contains("AXScrollToVisible") {
            AXUIElementPerformAction(element, "AXScrollToVisible" as CFString)
            usleep(150_000)
        }
        guard let frame = frame(of: element), frame.width >= 2, frame.height >= 2 else {
            log.append("  step 6 (mouse click): skipped, the button has no frame")
            return false
        }
        // Global accessibility coordinates have their origin top-left, like CGEvent's.
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var hit: AXUIElement?
        let hitResult = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        var hitPid: pid_t = 0
        if hitResult == .success, let hit { _ = AXUIElementGetPid(hit, &hitPid) }
        guard let hit, hitPid == pid, isSelfOrInside(hit, element) else {
            let what = hit.map { describe($0) } ?? "nothing (\(Self.name(hitResult)))"
            log.append("  step 6 (mouse click): skipped, at \(Int(point.x)),\(Int(point.y)) is \(what) of pid \(hitPid)")
            return false
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            log.append("  step 6 (mouse click): skipped, no event source")
            return false
        }
        let cursor = CGEvent(source: nil)?.location
        func post(_ type: CGEventType, at location: CGPoint) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: location, mouseButton: .left) else { return }
            if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
            event.post(tap: .cghidEventTap)
        }
        post(.mouseMoved, at: point)
        usleep(60_000)
        post(.leftMouseDown, at: point)
        usleep(50_000)
        post(.leftMouseUp, at: point)
        usleep(80_000)
        if let cursor { post(.mouseMoved, at: cursor) }
        log.append("  step 6 (mouse click): clicked at \(Int(point.x)),\(Int(point.y))")
        return true
    }

    /// Whether `hit` is `element` or inside it.
    private func isSelfOrInside(_ hit: AXUIElement, _ element: AXUIElement) -> Bool {
        var node: AXUIElement? = hit
        var steps = 0
        while let current = node, steps < 12 {
            if CFEqual(current, element) { return true }
            node = parent(of: current)
            steps += 1
        }
        return false
    }

    private func role(_ element: AXUIElement) -> String {
        string(element, kAXRoleAttribute as String) ?? "?"
    }

    private func actions(of element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let names else { return [] }
        return (names as NSArray).compactMap { $0 as? String }
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    /// Role, subrole, title, description, label, enabled, actions and frame of an element, for the log.
    private func describe(_ element: AXUIElement) -> String {
        func quoted(_ attribute: String) -> String {
            let text = (string(element, attribute) ?? "").replacingOccurrences(of: "\n", with: "⏎")
            return "\"" + (text.count > 60 ? String(text.prefix(60)) + "…" : text) + "\""
        }
        let subrole = string(element, kAXSubroleAttribute as String) ?? "-"
        let enabled = bool(element, kAXEnabledAttribute as String).map { $0 ? "yes" : "no" } ?? "?"
        let frameText = frame(of: element).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "?"
        return "\(role(element))/\(subrole) title=\(quoted(kAXTitleAttribute as String))"
            + " desc=\(quoted(kAXDescriptionAttribute as String)) label=\"\(buttonLabel(element))\""
            + " enabled=\(enabled) actions=[\(actions(of: element).joined(separator: ","))] frame=\(frameText)"
    }

    private static func name(_ error: AXError) -> String {
        switch error {
        case .success: return "ok"
        case .actionUnsupported: return "unsupported"
        case .cannotComplete: return "cannot complete"
        case .invalidUIElement: return "stale element"
        case .attributeUnsupported: return "attribute unsupported"
        case .notImplemented: return "not implemented"
        case .apiDisabled: return "API disabled"
        default: return "AXError \(error.rawValue)"
        }
    }

    /// Runs on `queue` every poll while prompts are watched. Empty `windows`: only checks the prompt
    /// already shown (the window is on another Space or closed).
    fileprivate func checkPrompt(windows: [AXUIElement]) {
        promptPolls += 1
        if let shown = shownPrompt {
            if currentSignature(of: shown) == shown.signature { return }
            dropPrompt() // answered in the app, or another prompt took its place
        }
        guard !windows.isEmpty else { return }

        let found = findPrompt(windows: windows)
        switch promptDebounce.observe(found?.signature) {
        case .appeared:
            guard let found else { return }
            if let earlier = candidatePrompt, earlier.signature == found.signature {
                found.firstSeen = earlier.firstSeen
            }
            candidatePrompt = nil
            shownPrompt = found
            DispatchQueue.main.async { [weak self] in self?.onPrompt?(.appeared(found)) }
        case .gone:
            dropPrompt()
            candidatePrompt = found
        case .none:
            if let found, candidatePrompt?.signature != found.signature { candidatePrompt = found }
            if found == nil { candidatePrompt = nil }
        }
    }

    fileprivate func clearPrompt() {
        dropPrompt()
        candidatePrompt = nil
        promptAnchor = nil
    }

    private func dropPrompt() {
        _ = promptDebounce.observe(nil)
        guard let shown = shownPrompt else { return }
        shownPrompt = nil
        DispatchQueue.main.async { [weak self] in self?.onPrompt?(.gone(shown.id)) }
    }

    /// Where the last prompt was, then around the composer; the whole window every other poll
    /// (or right away while a prompt waits for its second sighting).
    private func findPrompt(windows: [AXUIElement]) -> ClaudeAppPrompt? {
        var roots: [AXUIElement] = []
        if let promptAnchor, string(promptAnchor, kAXRoleAttribute as String) != nil { roots.append(promptAnchor) }
        if let anchor, string(anchor, kAXRoleAttribute as String) != nil { roots.append(parent(of: anchor) ?? anchor) }
        for root in roots {
            var scan = ButtonScan(budget: 800)
            if let prompt = scanForPrompt(root, scan: &scan) { return prompt }
        }
        guard promptPolls % 2 == 0 || candidatePrompt != nil else { return nil }
        var scan = ButtonScan(budget: 5000)
        for window in windows {
            if let prompt = scanForPrompt(window, scan: &scan) { return prompt }
            if scan.budget <= 0 { break }
        }
        return nil
    }

    private func scanForPrompt(_ root: AXUIElement, scan: inout ButtonScan) -> ClaudeAppPrompt? {
        collectButtons(root, depth: 0, scan: &scan)
        if scan.prompt == nil, !scan.found.isEmpty { settle(&scan) }
        return scan.prompt
    }

    /// Depth-first, last child first like `findStop`: prompts sit by the composer at the end of the
    /// window. Returns true to stop the whole walk.
    @discardableResult
    private func collectButtons(_ element: AXUIElement, depth: Int, scan: inout ButtonScan) -> Bool {
        if scan.prompt != nil || scan.budget <= 0 { return true }
        guard depth < 80 else { return false }
        scan.budget -= 1
        if !scan.found.isEmpty {
            scan.sinceFirst += 1
            if scan.sinceFirst > Self.promptNeighbourhood {
                settle(&scan)
                if scan.prompt != nil { return true }
            }
        }
        guard let role = string(element, kAXRoleAttribute as String) else { return false }
        if Self.pressableRoles.contains(role) {
            let label = buttonLabel(element)
            let kind = DesktopPermission.classify(label)
            if kind != .other, scan.found.count < 16 {
                scan.found.append(PromptButton(element: element, role: role, label: label, kind: kind))
            }
            return false
        }
        if Self.leafRoles.contains(role) { return false }
        for child in children(of: element, attribute: kAXChildrenAttribute as String).reversed() {
            if collectButtons(child, depth: depth + 1, scan: &scan) { return true }
        }
        return false
    }

    /// Decides whether the buttons found so far make a prompt; starts afresh either way.
    private func settle(_ scan: inout ButtonScan) {
        let found = scan.found
        scan.found = []
        scan.sinceFirst = 0
        guard let grouped = group(found), let prompt = makePrompt(container: grouped.0, members: grouped.1) else {
            logShape(found, prompt: nil)
            return
        }
        scan.prompt = prompt
        promptAnchor = parent(of: prompt.textRoot) ?? prompt.textRoot
        logShape(grouped.1, prompt: prompt)
    }

    /// The smallest container (up to five levels above an allow-type button) that also holds a
    /// deny-type button, with the buttons inside it.
    private func group(_ found: [PromptButton]) -> (AXUIElement, [PromptButton])? {
        guard DesktopPermission.isPrompt(found.map { $0.kind }) else { return nil }
        let chains = found.map { ancestors(of: $0.element, levels: 5) }
        for level in 0..<5 {
            for (index, button) in found.enumerated() where button.kind.isAllow && level < chains[index].count {
                let container = chains[index][level]
                let members = found.indices.filter { other in
                    chains[other].contains { CFEqual($0, container) }
                }.map { found[$0] }
                if DesktopPermission.isPrompt(members.map { $0.kind }) { return (container, members) }
            }
        }
        return nil
    }

    private func makePrompt(container: AXUIElement, members: [PromptButton]) -> ClaudeAppPrompt? {
        let ordered = Array(members.reversed())
        // Of several buttons of one kind, a real button over a menu item or radio button.
        func pick(_ kind: PermissionButtonKind) -> PromptButton? {
            let candidates = ordered.filter { $0.kind == kind }
            return DesktopPermission.preferredIndex(roles: candidates.map { $0.role }).map { candidates[$0] }
        }
        guard let deny = pick(.deny) else { return nil }
        let allow = pick(.allow)
        let always = pick(.allowAlways)
        let labels = ordered.map { $0.label }
        let (root, texts) = nearbyTexts(container)
        let info = DesktopPermission.summary(texts: texts, buttonLabels: labels)
        return ClaudeAppPrompt(info: info, signature: DesktopPermission.signature(buttonLabels: labels, info: info),
                               allowButton: allow?.element, alwaysButton: always?.element,
                               denyButton: deny.element, alwaysLabel: always?.label,
                               buttons: ordered.map { $0.element }, textRoot: root, texts: texts)
    }

    /// The prompt's signature as it is on screen now; nil once its buttons are gone.
    private func currentSignature(of prompt: ClaudeAppPrompt) -> String? {
        var labels: [String] = []
        for button in prompt.buttons {
            guard string(button, kAXRoleAttribute as String) != nil, parent(of: button) != nil else { return nil }
            labels.append(buttonLabel(button))
        }
        guard string(prompt.textRoot, kAXRoleAttribute as String) != nil else { return nil }
        let info = DesktopPermission.summary(texts: collectTexts(prompt.textRoot).texts, buttonLabels: labels)
        return DesktopPermission.signature(buttonLabels: labels, info: info)
    }

    /// Title, description or value; else the text inside the button.
    private func buttonLabel(_ element: AXUIElement) -> String {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if let text = string(element, attribute as String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty { return text }
        }
        for child in children(of: element, attribute: kAXChildrenAttribute as String).prefix(4)
        where string(child, kAXRoleAttribute as String) == (kAXStaticTextRole as String) {
            if let text = string(child, kAXValueAttribute as String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty { return text }
        }
        return ""
    }

    /// Up to `levels` parents, stopping below the page / window.
    private func ancestors(of element: AXUIElement, levels: Int) -> [AXUIElement] {
        var list: [AXUIElement] = []
        var node = element
        while list.count < levels, let up = parent(of: node) {
            let role = string(up, kAXRoleAttribute as String)
            if role == nil || role == "AXWebArea" || role == (kAXWindowRole as String) { break }
            list.append(up)
            node = up
        }
        return list
    }

    /// The texts of the prompt: the button row's own, or a few levels up until there are some
    /// (without climbing into the whole conversation).
    private func nearbyTexts(_ container: AXUIElement) -> (AXUIElement, [String]) {
        var root = container
        var best = collectTexts(container)
        var level = 0
        while best.texts.count < 2, level < 3, let up = parent(of: root) {
            let role = string(up, kAXRoleAttribute as String)
            if role == nil || role == "AXWebArea" || role == (kAXWindowRole as String) { break }
            let wider = collectTexts(up)
            if wider.exhausted { break }
            root = up
            best = wider
            level += 1
        }
        return (root, best.texts)
    }

    /// Static texts in document order, skipping buttons and text fields. Runs of sibling texts are
    /// joined (code is often split into one text per highlighted token).
    private func collectTexts(_ root: AXUIElement) -> (texts: [String], exhausted: Bool) {
        var texts: [String] = []
        var budget = 300
        func flush(_ run: inout String) {
            let text = run.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { texts.append(text) }
            run = ""
        }
        func walk(_ element: AXUIElement, depth: Int) {
            guard budget > 0, depth < 40, texts.count < 20 else { return }
            budget -= 1
            guard let role = string(element, kAXRoleAttribute as String) else { return }
            if Self.pressableRoles.contains(role) || role == (kAXTextAreaRole as String)
                || role == (kAXTextFieldRole as String) { return }
            if role == (kAXStaticTextRole as String) {
                var run = string(element, kAXValueAttribute as String) ?? ""
                flush(&run)
                return
            }
            var run = ""
            for child in children(of: element, attribute: kAXChildrenAttribute as String) {
                guard budget > 0 else { break }
                if string(child, kAXRoleAttribute as String) == (kAXStaticTextRole as String) {
                    budget -= 1
                    run += string(child, kAXValueAttribute as String) ?? ""
                } else {
                    flush(&run)
                    walk(child, depth: depth + 1)
                }
            }
            flush(&run)
        }
        walk(root, depth: 0)
        return (texts, budget <= 0)
    }

    // MARK: Diagnostics

    /// Writes what the found buttons look like to the log, once per prompt (or set of loose buttons),
    /// so a prompt the watcher misses on a real app can be told from the log.
    private func logShape(_ buttons: [PromptButton], prompt: ClaudeAppPrompt?) {
        let key = (prompt?.signature ?? "loose") + "|" + buttons.map { $0.label }.sorted().joined(separator: "|")
        guard !loggedShapes.contains(key) else { return }
        if loggedShapes.count > 200 { loggedShapes.removeAll() }
        loggedShapes.insert(key)

        func clip(_ text: String) -> String {
            let line = text.replacingOccurrences(of: "\n", with: "⏎")
            return line.count > 120 ? String(line.prefix(120)) + "…" : line
        }
        var lines = ["\(Self.timestamp()) \(prompt == nil ? "allow/deny-like buttons, not a prompt" : "prompt")"]
        for button in buttons.reversed() {
            let path = ancestors(of: button.element, levels: 4)
                .compactMap { string($0, kAXRoleAttribute as String) }.joined(separator: " < ")
            lines.append("  \(button.role) \"\(clip(button.label))\" = \(button.kind)   in \(path)")
        }
        var texts: [String] = []
        if let prompt {
            texts = prompt.texts
            lines.append("  texts from \(string(prompt.textRoot, kAXRoleAttribute as String) ?? "?")")
        } else if let first = buttons.first, let up = parent(of: first.element) {
            texts = collectTexts(parent(of: up) ?? up).texts
        }
        for text in texts.prefix(8) { lines.append("  text \"\(clip(text))\"") }
        if let prompt { lines.append("  card: \(clip(prompt.info.title)) | \(clip(prompt.info.detail))") }
        appendLog(lines.joined(separator: "\n") + "\n")
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    /// Appends to the log, keeping it under ~200 KB (the older half goes).
    private func appendLog(_ text: String) {
        let url = Self.logURL
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(text.utf8)
        let size = ((try? manager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        if size + data.count > Self.maxLogSize, let old = try? Data(contentsOf: url) {
            try? (old.suffix(Self.maxLogSize / 2) + data).write(to: url, options: .atomic)
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
