import Foundation

/// One event posted by a Claude Code hook (the JSON Claude Code pipes to the hook's stdin).
public struct HookEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case sessionStart
        case promptSubmitted
        case toolStarted(String)
        case toolFinished(String)
        case permissionRequest(String?)
        /// You allowed a tool in the notch: it runs now (its PreToolUse already counted it).
        case permissionAnswered(String)
        case waitingForInput(String?)
        case stop
        case subagentStop
        case preCompact
        case sessionEnd
        case other(String)
    }

    public let kind: Kind
    public let sessionId: String
    public let cwd: String?

    public init(kind: Kind, sessionId: String, cwd: String? = nil) {
        self.kind = kind
        self.sessionId = sessionId
        self.cwd = cwd
    }

    /// Folder name of the project the session runs in, e.g. "claudenook".
    public var projectName: String {
        guard let cwd, !cwd.isEmpty else { return "Claude Code" }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? "Claude Code" : name
    }

    public static func decode(_ data: Data) -> HookEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any],
              let name = json["hook_event_name"] as? String
        else { return nil }

        let sessionId = (json["session_id"] as? String) ?? "unknown"
        let cwd = json["cwd"] as? String
        let tool = (json["tool_name"] as? String) ?? "Tool"
        let message = json["message"] as? String

        let kind: Kind
        switch name {
        case "SessionStart":
            kind = .sessionStart
        case "UserPromptSubmit":
            kind = .promptSubmitted
        case "PreToolUse":
            kind = .toolStarted(tool)
        case "PostToolUse", "PostToolUseFailure":
            kind = .toolFinished(tool)
        case "PermissionRequest":
            kind = .permissionRequest(message)
        case "Notification":
            let type = json["notification_type"] as? String
            let mentionsPermission = message?.lowercased().contains("permission") ?? false
            if type == "permission_prompt" || (type == nil && mentionsPermission) {
                kind = .permissionRequest(message)
            } else {
                kind = .waitingForInput(message)
            }
        case "Stop":
            kind = .stop
        case "SubagentStop":
            kind = .subagentStop
        case "PreCompact":
            kind = .preCompact
        case "SessionEnd":
            kind = .sessionEnd
        default:
            kind = .other(name)
        }
        return HookEvent(kind: kind, sessionId: sessionId, cwd: cwd)
    }
}
