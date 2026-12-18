import Foundation

/// Extra settings for the notch chat's own `claude --print` runs.
public enum ChatSettings {
    /// JSON for `--settings`: ClaudeNook's PermissionRequest hook, so tools the chat wants to use are
    /// approved in the notch even if the hooks were never installed in ~/.claude/settings.json.
    /// It's the exact handler the installer adds, and Claude Code runs an identical handler only once.
    public static func json(port: Int) -> String {
        let hook: [String: Any] = [
            "type": "command",
            "command": HookSettingsMerger.permissionCommand(port: port),
            "timeout": HookSettingsMerger.permissionTimeout,
        ]
        let settings: [String: Any] = [
            "hooks": [HookSettingsMerger.permissionEvent: [["matcher": "*", "hooks": [hook]] as [String: Any]]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Reasoning effort for the notch chat (`claude --effort <level>`). "" lets the model decide.
public enum ChatEffort {
    public static let levels = ["low", "medium", "high", "xhigh", "max"]

    /// Levels a model accepts: the 5.x models take all five, the 4.6 ones have no "xhigh".
    public static func levels(for modelId: String) -> [String] {
        if modelId.contains("-4-6") { return levels.filter { $0 != "xhigh" } }
        return ClaudeModel.all.contains { $0.id == modelId } ? levels : []
    }

    /// The stored level if the model takes it, otherwise "" (Default).
    public static func valid(_ level: String, for modelId: String) -> String {
        levels(for: modelId).contains(level) ? level : ""
    }

    public static func name(_ level: String) -> String {
        switch level {
        case "": return "Default"
        case "xhigh": return "Extra high"
        default: return level.prefix(1).uppercased() + level.dropFirst()
        }
    }
}
