import AppKit
import NookCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let model = AppModel.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.start()
        setUpStatusItem()
        if !UserDefaults.standard.bool(forKey: "didWelcome") {
            UserDefaults.standard.set(true, forKey: "didWelcome")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { SettingsWindowController.shared.show() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return true
    }

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "asterisk", accessibilityDescription: "ClaudeNook")
            image?.isTemplate = true
            button.image = image
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let state = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(.separator())

        menu.addItem(item("Open Chat", #selector(openChat)))
        menu.addItem(item("Open Box", #selector(openBox)))
        menu.addItem(.separator())

        let mascot = item("Show Little Claude", #selector(toggleMascot))
        mascot.state = UserDefaults.standard.bool(forKey: SettingsKey.mascotEnabled) ? .on : .off
        menu.addItem(mascot)
        menu.addItem(item(model.focus.phase == .off ? "Start Focus Timer" : "Stop Focus Timer", #selector(toggleFocus)))
        if !model.hooksInstalled {
            menu.addItem(item("Install Claude Code Hooks…", #selector(installHooks)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(item("Quit ClaudeNook", #selector(quit), key: "q"))
    }

    private var statusLine: String {
        switch model.activity {
        case .thinking: return "Claude is working · \(model.activityDetail ?? "Thinking")"
        case .waiting: return "Claude Code needs your permission"
        case .idle: return "Claude is hanging out"
        case .sleeping: return "Claude is asleep"
        }
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openChat() { model.notch.open(mode: .claude, focusInput: true) }
    @objc private func openBox() { model.notch.open(mode: .box) }
    @objc private func toggleFocus() { model.toggleFocus() }
    @objc private func installHooks() { model.installHooks() }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleMascot() {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: SettingsKey.mascotEnabled), forKey: SettingsKey.mascotEnabled)
    }
}
