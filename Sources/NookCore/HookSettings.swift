import Foundation

/// Adds or removes ClaudeNook's hooks in a Claude Code `settings.json` object.
/// Works on the parsed JSON so every other setting is left untouched.
public enum HookSettingsMerger {
    /// Every command we add ends with this, so we can find (and remove) only our own entries.
    public static let marker = "# claudenook"

    /// Events we listen to, with the matcher each one needs (nil = no matcher field).
    public static let events: [(name: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("UserPromptSubmit", nil),
        ("PreToolUse", "*"),
        ("PostToolUse", "*"),
        ("Notification", nil),
        ("Stop", nil),
        ("SubagentStop", nil),
        ("PreCompact", nil),
        ("SessionEnd", nil),
    ]

    public static func command(port: Int) -> String {
        "curl -s -m 1 -X POST -H 'Content-Type: application/json' --data-binary @- "
            + "http://127.0.0.1:\(port)/hook >/dev/null 2>&1 || true \(marker)"
    }

    public static func isInstalled(_ settings: [String: Any]) -> Bool {
        guard let hooks = settings["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { value in
            groups(value).contains { group in commands(group).contains { $0.contains(marker) } }
        }
    }

    /// Returns the new settings and the events that got a hook.
    public static func install(into settings: [String: Any], port: Int) -> (settings: [String: Any], added: [String]) {
        var result = uninstall(from: settings).settings
        var hooks = (result["hooks"] as? [String: Any]) ?? [:]
        var added: [String] = []
        for (name, matcher) in events {
            var list = groups(hooks[name])
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": command(port: port), "timeout": 2] as [String: Any]],
            ]
            if let matcher { group["matcher"] = matcher }
            list.append(group)
            hooks[name] = list
            added.append(name)
        }
        result["hooks"] = hooks
        return (result, added)
    }

    /// Returns the new settings and how many hook commands were removed.
    public static func uninstall(from settings: [String: Any]) -> (settings: [String: Any], removed: Int) {
        guard var hooks = settings["hooks"] as? [String: Any] else { return (settings, 0) }
        var removed = 0
        for (name, value) in hooks {
            guard let list = value as? [[String: Any]] else { continue }
            var keptGroups: [[String: Any]] = []
            for var group in list {
                guard let entries = group["hooks"] as? [[String: Any]] else {
                    keptGroups.append(group)
                    continue
                }
                let kept = entries.filter { !((($0["command"] as? String) ?? "").contains(marker)) }
                removed += entries.count - kept.count
                if kept.isEmpty { continue }
                group["hooks"] = kept
                keptGroups.append(group)
            }
            hooks[name] = keptGroups.isEmpty ? nil : keptGroups
        }
        var result = settings
        result["hooks"] = hooks.isEmpty ? nil : hooks
        return (result, removed)
    }

    private static func groups(_ value: Any?) -> [[String: Any]] {
        (value as? [[String: Any]]) ?? []
    }

    private static func commands(_ group: [String: Any]) -> [String] {
        ((group["hooks"] as? [[String: Any]]) ?? []).compactMap { $0["command"] as? String }
    }
}
