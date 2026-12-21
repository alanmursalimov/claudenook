import AppKit
import NookCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let model = AppModel.shared
    private var defaultsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setUpMainMenu()
        model.start()
        AppUpdater.shared.start { [model] in model.canRestartUnnoticed }
        applyStatusItemSetting()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.applyStatusItemSetting() }
        if !UserDefaults.standard.bool(forKey: "didWelcome") {
            UserDefaults.standard.set(true, forKey: "didWelcome")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { SettingsWindowController.shared.show() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return true
    }

    /// The menu bar never shows it (accessory app), but its shortcuts make ⌘C/⌘V/⌘X/⌘A/⌘Z work
    /// in every text field: Settings, the chat and claude.ai.
    private func setUpMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit ClaudeNook", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func applyStatusItemSetting() {
        let show = UserDefaults.standard.bool(forKey: SettingsKey.showMenuBarIcon)
        if show && statusItem == nil {
            setUpStatusItem()
        } else if !show, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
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
        model.recheckHooks()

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
        } else if model.hooksNeedUpdate {
            menu.addItem(item("Update Claude Code Hooks…", #selector(installHooks)))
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
