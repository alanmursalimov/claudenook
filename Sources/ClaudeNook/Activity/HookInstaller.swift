import AppKit
import NookCore

/// Adds ClaudeNook's hooks to `~/.claude/settings.json`, after asking, with a backup.
enum HookInstaller {
    static var settingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    static func readSettings() throws -> [String: Any] {
        let url = settingsURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.isEmpty { return [:] }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "ClaudeNook", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "settings.json isn't a JSON object."])
        }
        return json
    }

    static func isInstalled() -> Bool {
        (try? readSettings()).map(HookSettingsMerger.isInstalled) ?? false
    }

    /// Installed with every hook this version adds, pointing at `port`.
    static func isCurrent(port: Int) -> Bool {
        (try? readSettings()).map { HookSettingsMerger.isCurrent($0, port: port) } ?? false
    }

    @discardableResult
    static func install(port: Int) -> Bool {
        do {
            let current = try readSettings()
            let result = HookSettingsMerger.install(into: current, port: port)
            let updating = HookSettingsMerger.isInstalled(current) && !HookSettingsMerger.isCurrent(current, port: port)
            let alert = NSAlert()
            alert.messageText = updating ? "Update ClaudeNook's hooks for Claude Code?"
                : "Add ClaudeNook hooks to Claude Code?"
            let why = updating
                ? "The hooks in Claude Code's settings are from an older ClaudeNook. Without the update, "
                    + "permission requests from your other Claude Code sessions don't reach the notch, and "
                    + "little Claude can't tell when background tasks are running.\n\n"
                : ""
            alert.informativeText = why + """
            This adds one small hook to each of these events in \(settingsURL.path):

            \(result.added.joined(separator: ", "))

            Each hook only sends the event to ClaudeNook on this Mac (127.0.0.1:\(port)) and does nothing \
            if ClaudeNook isn't running. The PermissionRequest hook waits for you to approve or deny in the \
            notch (Claude Code asks as usual if ClaudeNook isn't running). Your other settings and hooks \
            stay as they are. A backup is saved next to the file first. Running Claude Code sessions (in the \
            terminal and in the Claude app) pick this up only when they restart.
            """
            alert.addButton(withTitle: updating ? "Update Hooks" : "Add Hooks")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            try write(result.settings)
            return true
        } catch {
            show(error)
            return false
        }
    }

    @discardableResult
    static func uninstall() -> Bool {
        do {
            let result = HookSettingsMerger.uninstall(from: try readSettings())
            guard result.removed > 0 else { return true }
            try write(result.settings)
            return true
        } catch {
            show(error)
            return false
        }
    }

    private static func write(_ settings: [String: Any]) throws {
        let url = settingsURL
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let backup = url.deletingLastPathComponent().appendingPathComponent("settings.json.claudenook-backup")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: url, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: settings,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    private static func show(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Couldn't update Claude Code settings"
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
