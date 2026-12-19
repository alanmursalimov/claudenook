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
        case subagentStart
        case subagentStop
        case preCompact
        case sessionEnd
        case other(String)
    }

    /// Work that keeps running after the tool call (or turn) that started it.
    public enum BackgroundKind: String, Equatable, Sendable {
        /// `run_in_background` Bash, or a command that moved to the background at its timeout.
        case shell
        case monitor
        case subagent
    }

    public enum BackgroundChange: Equatable, Sendable {
        /// - Parameter limit: the task's own time limit in seconds (a Monitor's timeout), if any.
        case started(BackgroundKind, id: String?, limit: TimeInterval?)
        /// Tasks that finished or were stopped. Empty when the event didn't say which one.
        case ended([String])
    }

    public let kind: Kind
    public let sessionId: String
    public let cwd: String?
    /// Set when the event comes from inside a subagent (and on SubagentStart / SubagentStop, the
    /// subagent itself).
    public let agentId: String?
    public let background: BackgroundChange?

    public init(kind: Kind, sessionId: String, cwd: String? = nil, agentId: String? = nil,
                background: BackgroundChange? = nil) {
        self.kind = kind
        self.sessionId = sessionId
        self.cwd = cwd
        self.agentId = agentId
        self.background = background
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
        let agentId = (json["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var background: BackgroundChange?

        let kind: Kind
        switch name {
        case "SessionStart":
            kind = .sessionStart
        case "UserPromptSubmit":
            kind = .promptSubmitted
            // A background task's report wakes Claude up as a prompt.
            let finished = finishedTaskIds(inNotification: (json["prompt"] as? String) ?? "")
            if !finished.isEmpty { background = .ended(finished) }
        case "PreToolUse":
            kind = .toolStarted(tool)
        case "PostToolUse", "PostToolUseFailure":
            kind = .toolFinished(tool)
            if name == "PostToolUse" {
                background = backgroundChange(tool: tool, input: (json["tool_input"] as? [String: Any]) ?? [:],
                                              response: json["tool_response"])
            }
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
        case "SubagentStart":
            kind = .subagentStart
            background = .started(.subagent, id: agentId, limit: nil)
        case "SubagentStop":
            kind = .subagentStop
            background = .ended(agentId.map { [$0] } ?? [])
        case "PreCompact":
            kind = .preCompact
        case "SessionEnd":
            kind = .sessionEnd
        default:
            kind = .other(name)
        }
        return HookEvent(kind: kind, sessionId: sessionId, cwd: cwd, agentId: agentId, background: background)
    }

    // MARK: Background work

    static let stopTools: Set<String> = ["TaskStop", "KillShell", "KillBash"]
    static let outputTools: Set<String> = ["TaskOutput", "BashOutput"]
    static let finishedStatuses: Set<String> = ["completed", "failed", "killed", "stopped", "cancelled",
                                                "canceled", "error", "timeout", "timed_out"]

    /// What a finished tool call did to background work (PostToolUse only).
    static func backgroundChange(tool: String, input: [String: Any], response: Any?) -> BackgroundChange? {
        let output = response as? [String: Any] ?? [:]
        func text(_ object: [String: Any], _ keys: [String]) -> String? {
            for key in keys {
                if let value = object[key] as? String, !value.isEmpty { return value }
            }
            return nil
        }
        let inputId = text(input, ["task_id", "shell_id", "bash_id"])

        if stopTools.contains(tool) {
            return .ended(inputId.map { [$0] } ?? [])
        }
        if outputTools.contains(tool) {
            let status = (output["status"] as? String) ?? ((output["task"] as? [String: Any])?["status"] as? String)
            guard let status, finishedStatuses.contains(status.lowercased()) else { return nil }
            return .ended(inputId.map { [$0] } ?? [])
        }
        let outputId = text(output, ["backgroundTaskId", "taskId", "task_id", "shellId", "bash_id"])
        if tool == "Monitor" {
            var limit: TimeInterval?
            let ms = (input["timeout_ms"] as? Double) ?? (input["timeout_ms"] as? Int).map(Double.init)
            if (input["persistent"] as? Bool) != true, let ms, ms > 0 {
                limit = ms / 1000
            }
            return .started(.monitor, id: outputId, limit: limit)
        }
        // Subagents are counted by SubagentStart / SubagentStop.
        if tool == "Task" || tool == "Agent" { return nil }
        let backgrounded = (input["run_in_background"] as? Bool) == true
            || output["backgroundTaskId"] is String
        return backgrounded ? .started(.shell, id: outputId, limit: nil) : nil
    }

    /// Ids of tasks a `<task-notification>` prompt reports as finished.
    static func finishedTaskIds(inNotification prompt: String) -> [String] {
        guard prompt.contains("<task-notification>") else { return [] }
        func value(_ tag: String, in text: Substring) -> String? {
            guard let open = text.range(of: "<\(tag)>"),
                  let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex)
            else { return nil }
            return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var ids: [String] = []
        for part in prompt.components(separatedBy: "<task-notification>").dropFirst() {
            let block = Substring(part.components(separatedBy: "</task-notification>").first ?? part)
            guard let id = value("task-id", in: block), !id.isEmpty,
                  let status = value("status", in: block), finishedStatuses.contains(status.lowercased())
            else { continue }
            ids.append(id)
        }
        return ids
    }
}
