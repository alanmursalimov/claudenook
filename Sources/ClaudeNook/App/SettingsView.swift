import AppKit
import EventKit
import ServiceManagement
import SwiftUI
import NookCore

final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: AppModel.shared))
            let window = NSWindow(contentViewController: host)
            window.title = "ClaudeNook Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 520, height: 600))
            window.center()
            self.window = window
        }
        AppModel.shared.notch?.close()
        AppModel.shared.recheckHooks()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var updater = AppUpdater.shared
    @AppStorage(SettingsKey.autoUpdate) private var autoUpdate = true
    @AppStorage(SettingsKey.mascotEnabled) private var mascotEnabled = true
    @AppStorage(SettingsKey.showMenuBarIcon) private var showMenuBarIcon = true
    @AppStorage(SettingsKey.mascotSize) private var mascotSize = 2.0
    @AppStorage(SettingsKey.sleepAfter) private var sleepAfter = 45.0
    @AppStorage(SettingsKey.claudePath) private var claudePath = ""
    @AppStorage(SettingsKey.hookPort) private var hookPort = 47823
    @AppStorage(SettingsKey.desktopWatcher) private var desktopWatcher = false

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var cliStatus: String?
    @State private var cliOK = false
    @State private var axTrusted = ClaudeDesktopWatcher.isTrusted
    @State private var calendarStatus = EKEventStore.authorizationStatus(for: .event)
    @State private var remindersStatus = EKEventStore.authorizationStatus(for: .reminder)

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                Toggle(isOn: $showMenuBarIcon) {
                    Text("Show icon in the menu bar")
                    Text("Hidden: open Settings with the gear in the open notch, or by opening ClaudeNook again from Applications.")
                }
                Toggle("Show little Claude", isOn: $mascotEnabled)
                Picker("Size", selection: $mascotSize) {
                    Text("Small").tag(2.0)
                    Text("Medium").tag(3.0)
                    Text("Large").tag(4.0)
                }
                .disabled(!mascotEnabled)
                LabeledContent("Falls asleep after") {
                    HStack {
                        Slider(value: $sleepAfter, in: 15...300, step: 15)
                            .frame(width: 180)
                        Text("\(Int(sleepAfter)) s").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
            }

            Section {
                LabeledContent("claude command") {
                    TextField("", text: $claudePath, prompt: Text("Found automatically"))
                        .frame(width: 220)
                }
                HStack {
                    Button("Test") { testCLI() }
                    if let cliStatus {
                        Image(systemName: cliOK ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(cliOK ? .green : .red)
                        Text(cliStatus).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } header: {
                Text("Chat")
            } footer: {
                Text("The notch chat runs your installed Claude Code (`claude`) and uses its sign-in, so your Claude plan covers it. Leave the path empty unless Test can't find it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Claude Code hooks") {
                    HStack {
                        Text(model.hooksInstalled ? (model.hooksNeedUpdate ? "Outdated" : "Installed") : "Not installed")
                            .foregroundStyle(model.hooksInstalled ? (model.hooksNeedUpdate ? Color.orange : Color.green) : Color.secondary)
                        if model.hooksInstalled {
                            Button("Remove") { model.uninstallHooks() }
                            if model.hooksNeedUpdate {
                                Button("Update…") { model.installHooks() }
                            } else {
                                Button("Reinstall") { model.installHooks() }
                            }
                        } else {
                            Button("Install…") { model.installHooks() }
                        }
                    }
                }
                if model.hooksNeedUpdate {
                    Text("Update so permission requests from every Claude Code session show in the notch, and little Claude keeps working while background tasks and subagents run. Restart running sessions afterwards.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Local port") {
                    TextField("", value: $hookPort, format: .number.grouping(.never))
                        .frame(width: 80)
                }
                if let error = model.hookServerError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Toggle("Watch the Claude desktop app (experimental)", isOn: $desktopWatcher)
                    .onChange(of: desktopWatcher) { _, on in
                        if on && !ClaudeDesktopWatcher.isTrusted { ClaudeDesktopWatcher.requestTrust() }
                    }
                if desktopWatcher {
                    LabeledContent("Accessibility") {
                        HStack {
                            Text(axTrusted ? "Allowed" : "Not allowed").foregroundStyle(axTrusted ? .green : .orange)
                            if !axTrusted {
                                Button("Open Settings") {
                                    open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Live activity")
            } footer: {
                Text("Hooks tell ClaudeNook when Claude Code starts thinking, runs a tool or finishes, and let you approve or deny its permission requests right in the notch. If you change the port, reinstall the hooks.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            BoxSettingsSection()

            Section("Calendar & Reminders") {
                LabeledContent("Calendar") { accessLabel(calendarStatus) }
                LabeledContent("Reminders") { accessLabel(remindersStatus) }
                if calendarStatus == .notDetermined || remindersStatus == .notDetermined {
                    Button("Allow access…") {
                        model.calendar.requestAccess()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { refreshStatuses() }
                    }
                } else if calendarStatus != .fullAccess || remindersStatus != .fullAccess {
                    Button("Open Privacy Settings") {
                        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
                    }
                }
            }

            GoogleCalendarSettingsSection(google: model.calendar.google)

            Section {
                Toggle(isOn: $autoUpdate) {
                    Text("Update automatically")
                    Text("Looks for a new version on GitHub every few hours. Installs it and restarts when Claude is idle, the notch and Settings are closed, and the Code chat is empty.")
                }
                .onChange(of: autoUpdate) { _, _ in updater.automaticStep() }
                HStack {
                    updateStatus.font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    Spacer()
                    updateButtons
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("After an update, macOS may ask again for Calendar, Reminders, Accessibility, Automation (Now playing) and Keychain access.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack(spacing: 10) {
                    SparkShape().fill(ClaudeTheme.orange).frame(width: 22, height: 22)
                    VStack(alignment: .leading) {
                        Text("ClaudeNook").font(.headline)
                        Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Quit") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 600)
        .onAppear { refreshStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatuses()
        }
    }

    private var updateStatus: Text {
        switch updater.state {
        case .idle: return Text("Not checked yet")
        case .checking: return Text("Checking…")
        case .upToDate: return Text("You have the latest version")
        case .available(let version): return Text("Version \(version) is available")
        case .installing(let version): return Text("Installing \(version)…")
        case .failed(let message): return Text(message)
        }
    }

    @ViewBuilder
    private var updateButtons: some View {
        switch updater.state {
        case .checking, .installing:
            ProgressView().controlSize(.small)
        case .available:
            Button("Update and restart") { updater.install() }
        case .failed:
            Button("Download page") { NSWorkspace.shared.open(AppRelease.latest) }
            Button("Check now") { updater.check() }
        case .idle, .upToDate:
            Button("Check now") { updater.check() }
        }
    }

    @ViewBuilder
    private func accessLabel(_ status: EKAuthorizationStatus) -> some View {
        switch status {
        case .fullAccess: Text("Allowed").foregroundStyle(.green)
        case .notDetermined: Text("Not asked yet").foregroundStyle(.secondary)
        default: Text("Not allowed").foregroundStyle(.orange)
        }
    }

    private func refreshStatuses() {
        axTrusted = ClaudeDesktopWatcher.isTrusted
        calendarStatus = EKEventStore.authorizationStatus(for: .event)
        remindersStatus = EKEventStore.authorizationStatus(for: .reminder)
        launchAtLogin = SMAppService.mainApp.status == .enabled
        model.recheckHooks()
    }

    private func testCLI() {
        cliStatus = "Checking…"
        cliOK = false
        ClaudeCLIClient.checkVersion(customPath: claudePath) { result in
            switch result {
            case .success(let version):
                cliOK = true
                cliStatus = version
            case .failure(let error):
                cliOK = false
                cliStatus = error.localizedDescription
            }
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("ClaudeNook: launch at login failed: \(error)")
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func open(_ url: String) {
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
}
