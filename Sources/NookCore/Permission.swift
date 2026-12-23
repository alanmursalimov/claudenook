import Foundation

/// A Claude Code `PermissionRequest` hook payload: the tool call waiting for approve / deny.
public struct PermissionRequestInfo: Equatable, Sendable {
    public let sessionId: String
    public let cwd: String?
    public let toolName: String
    /// MCP server name for `mcp__server__tool` tools.
    public let mcpServer: String?
    /// Short human title, e.g. "Bash", "Edit · Package.swift", "Fetch · example.com", "github · create_issue".
    public let title: String
    /// What the tool is about to do: the command, file, URL, pattern, or compact JSON of its input.
    public let detail: String
    /// The tool input's `description`, if it has one (Bash and Task do).
    public let description: String?
    /// `permission_suggestions` exactly as Claude Code sent them (a JSON array), for "Always allow".
    public let suggestions: Data?
    /// Set when a subagent asks.
    public let agentId: String?
    /// The questions of an `AskUserQuestion` call, answered with `.answer`.
    public let questions: [PermissionQuestion]
    /// The tool's input exactly as Claude Code sent it, kept only for `inputEchoTools`.
    let toolInput: Data?

    /// Claude Code ignores a plain "allow" for these (its prompt just stays): the answer must carry
    /// the tool's input as `updatedInput`.
    static let inputEchoTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    public var hasAlwaysOption: Bool { suggestions != nil }

    /// Tools that need the real Claude Code UI (answering them from the notch would skip their question).
    public var prefersTerminal: Bool { toolName == "AskUserQuestion" && (questions.isEmpty || toolInput == nil) }

    /// Folder name of the project, e.g. "claudenook".
    public var projectName: String {
        HookEvent(kind: .other("PermissionRequest"), sessionId: sessionId, cwd: cwd).projectName
    }

    public init(sessionId: String, cwd: String?, toolName: String, mcpServer: String? = nil, title: String,
                detail: String, description: String? = nil, suggestions: Data? = nil, agentId: String? = nil,
                questions: [PermissionQuestion] = [], toolInput: Data? = nil) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.toolName = toolName
        self.mcpServer = mcpServer
        self.title = title
        self.detail = detail
        self.description = description
        self.suggestions = suggestions
        self.agentId = agentId
        self.questions = questions
        self.toolInput = toolInput
    }

    static let maxDetail = 4000
    static let maxJSONDetail = 600

    public static func decode(_ data: Data) -> PermissionRequestInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any]
        else { return nil }
        if let name = json["hook_event_name"] as? String, name != "PermissionRequest" { return nil }
        guard let tool = json["tool_name"] as? String, !tool.isEmpty else { return nil }

        let input = (json["tool_input"] as? [String: Any]) ?? [:]
        let sessionId = (json["session_id"] as? String) ?? "unknown"
        let cwd = json["cwd"] as? String

        var server: String?
        var mcpTool: String?
        if tool.hasPrefix("mcp__") {
            let parts = tool.dropFirst(5).components(separatedBy: "__")
            if parts.count >= 2 {
                server = parts[0]
                mcpTool = parts.dropFirst().joined(separator: "__")
            }
        }
        if let object = json["mcp_server"] as? [String: Any], let name = object["name"] as? String, !name.isEmpty {
            server = name
        } else if let name = json["mcp_server"] as? String, !name.isEmpty {
            server = name
        }

        let (title, detail) = describe(tool: tool, input: input, server: server, mcpTool: mcpTool)

        var suggestions: Data?
        if let list = json["permission_suggestions"] as? [Any], !list.isEmpty,
           JSONSerialization.isValidJSONObject(list) {
            suggestions = try? JSONSerialization.data(withJSONObject: list)
        }

        let description = (input["description"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }

        return PermissionRequestInfo(sessionId: sessionId, cwd: cwd, toolName: tool, mcpServer: server,
                                     title: title, detail: detail, description: description,
                                     suggestions: suggestions,
                                     agentId: (json["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                     questions: tool == "AskUserQuestion" ? PermissionQuestion.decode(input) : [],
                                     toolInput: inputEchoTools.contains(tool)
                                         ? try? JSONSerialization.data(withJSONObject: input) : nil)
    }

    private static func describe(tool: String, input: [String: Any], server: String?,
                                 mcpTool: String?) -> (String, String) {
        func string(_ key: String) -> String? {
            guard let value = input[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        func file(_ path: String) -> String {
            let name = URL(fileURLWithPath: path).lastPathComponent
            return name.isEmpty ? path : name
        }
        func firstLine(_ text: String) -> String {
            let line = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            return line.trimmingCharacters(in: .whitespaces)
        }

        switch tool {
        case "Bash":
            if let command = string("command") { return ("Bash", clip(command, maxDetail)) }
        case "Edit":
            if let path = string("file_path") {
                var lines = [path]
                if let old = string("old_string") { lines.append("− " + firstLine(old)) }
                if let new = input["new_string"] as? String { lines.append("+ " + firstLine(new)) }
                return ("Edit · " + file(path), clip(lines.joined(separator: "\n"), maxDetail))
            }
        case "MultiEdit":
            if let path = string("file_path") {
                let count = (input["edits"] as? [Any])?.count ?? 0
                let summary = count == 1 ? "1 edit" : "\(count) edits"
                return ("Edit · " + file(path), clip(path + "\n" + summary, maxDetail))
            }
        case "Write":
            if let path = string("file_path") {
                let content = (input["content"] as? String) ?? ""
                let lines = content.isEmpty ? 0 : content.split(separator: "\n", omittingEmptySubsequences: false).count
                let summary = lines == 1 ? "1 line" : "\(lines) lines"
                return ("Write · " + file(path), clip(path + "\n" + summary, maxDetail))
            }
        case "NotebookEdit":
            if let path = string("notebook_path") ?? string("file_path") {
                return ("Edit · " + file(path), clip(path, maxDetail))
            }
        case "Read":
            if let path = string("file_path") { return ("Read · " + file(path), clip(path, maxDetail)) }
        case "WebFetch":
            if let url = string("url") {
                let host = URL(string: url)?.host ?? url
                return ("Fetch · " + host, clip(url, maxDetail))
            }
        case "WebSearch":
            if let query = string("query") { return ("Web search", clip(query, maxDetail)) }
        case "Glob", "Grep":
            if let pattern = string("pattern") {
                let path = string("path").map { "\n" + $0 } ?? ""
                return (tool, clip(pattern + path, maxDetail))
            }
        case "ExitPlanMode":
            if let plan = string("plan") { return ("Plan", clip(plan, maxDetail)) }
        default:
            break
        }

        let title: String
        if let server, let mcpTool {
            title = server + " · " + mcpTool
        } else if let server {
            title = server + " · " + tool
        } else {
            title = tool
        }
        return (title, compactJSON(input))
    }

    static func compactJSON(_ input: [String: Any]) -> String {
        guard !input.isEmpty, JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return clip(String(decoding: data, as: UTF8.self), maxJSONDetail)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// The hook's stdout for this request and decision (empty = no decision).
    public func responseBody(for decision: PermissionDecision) -> Data {
        // A question needs an answer; "allow" alone would leave it open.
        if toolName == "AskUserQuestion", decision == .allow || decision == .allowAlways { return Data() }
        return decision.responseBody(suggestions: suggestions, toolInput: toolInput)
    }
}

/// How you answered a permission request in the notch.
public enum PermissionDecision: Equatable, Sendable {
    case allow
    /// Allow, and add the rule Claude Code suggested (`permission_suggestions`).
    case allowAlways
    case deny
    /// Answers to an `AskUserQuestion` call: question text to the chosen label(s).
    case answer([String: String])
    /// No decision: Claude Code shows its own prompt in the terminal.
    case passToTerminal

    public static let denyMessage = "Denied from ClaudeNook"

    /// JSON the `PermissionRequest` hook prints on stdout. Empty for `.passToTerminal`.
    /// - Parameter toolInput: sent back as `updatedInput` with every kind of "allow", for tools that need it.
    public func responseBody(suggestions: Data?, toolInput: Data? = nil) -> Data {
        var decision: [String: Any]
        let input = toolInput.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        switch self {
        case .passToTerminal:
            return Data()
        case .allow:
            decision = ["behavior": "allow"]
            if let input { decision["updatedInput"] = input }
        case .allowAlways:
            decision = ["behavior": "allow"]
            if let input { decision["updatedInput"] = input }
            if let suggestions, let list = try? JSONSerialization.jsonObject(with: suggestions) as? [Any], !list.isEmpty {
                decision["updatedPermissions"] = Self.alwaysUpdates(list)
            }
        case .answer(let answers):
            // Without the questions there is nothing to answer: let Claude Code ask itself.
            guard var input else { return Data() }
            input["answers"] = answers
            decision = ["behavior": "allow", "updatedInput": input]
        case .deny:
            decision = ["behavior": "deny", "message": Self.denyMessage]
        }
        let object: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": decision,
            ] as [String: Any],
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Next to a rule for this tool, Claude Code may also suggest switching the whole session to another
    /// permission mode. "Always allow" is about the rule, so the mode switch stays out; it is only used
    /// when there is no rule (then it is what "always" means, e.g. for edits).
    static func alwaysUpdates(_ suggestions: [Any]) -> [Any] {
        func type(_ item: Any) -> String? { (item as? [String: Any])?["type"] as? String }
        guard suggestions.contains(where: { type($0) == "addRules" }) else { return suggestions }
        return suggestions.filter { type($0) != "setMode" }
    }
}
