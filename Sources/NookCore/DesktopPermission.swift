import Foundation

/// What a button in the Claude desktop app's permission prompt does.
public enum PermissionButtonKind: Equatable, Sendable {
    case allow
    /// "Always allow", "Allow for this session", "Yes, and don't ask again", ...
    case allowAlways
    case deny
    case other

    public var isAllow: Bool { self == .allow || self == .allowAlways }
}

/// Pure helpers for the permission prompts the Claude desktop app shows itself (only some of its versions
/// also run the `PermissionRequest` hook). The app finds them through Accessibility; this reads what it found.
public enum DesktopPermission {
    /// Session id of requests read from the Claude app (the app doesn't tell which session asks).
    public static let sessionId = "claude-desktop-app"
    /// A hook request this close to an app prompt is the same request: the hook's card wins.
    public static let hookOverlap: TimeInterval = 2

    static let denyFirstWords: Set<String> = [
        "deny", "reject", "decline", "no", "never", "block", "refuse",
        "ablehnen", "verweigern", "nein", "niemals", "blockieren",
        "refuser", "non", "jamais", "rejeter",
        "denegar", "rechazar", "nunca", "bloquear",
        "nega", "negare", "rifiuta", "rifiutare", "mai",
    ]
    static let denyPhrases = [
        "dont allow", "do not allow", "not allow", "nicht erlauben", "nicht zulassen", "ne pas autoriser",
        "no permitir", "non consentire", "non permettere",
    ]
    static let allowWords: Set<String> = [
        "allow", "yes", "approve", "accept",
        "erlauben", "zulassen", "ja", "genehmigen", "akzeptieren",
        "autoriser", "oui", "accepter", "approuver",
        "permitir", "si", "sí", "sì", "aprobar", "aceptar",
        "consenti", "consentire", "permetti", "approva", "accetta",
    ]
    static let alwaysWords: Set<String> = ["always", "immer", "toujours", "siempre", "sempre", "remember"]
    static let alwaysPhrases = [
        "dont ask again", "do not ask again", "for this session", "for the session", "for this chat",
        "for this conversation", "for all", "allow all",
        "nicht mehr fragen", "nicht erneut fragen", "nicht wieder fragen", "für diese sitzung", "für diesen chat",
        "pour cette session", "ne plus demander", "para esta sesión", "no volver a preguntar",
        "per questa sessione", "non chiedere più",
    ]
    /// Longer labels are sentences, not buttons.
    static let maxLabel = 120
    /// Keyboard hints some buttons carry in their text ("Allow (Enter)", "Esc Deny"); dropped at either end.
    static let keyHintWords: Set<String> = [
        "enter", "return", "esc", "escape", "tab", "cmd", "ctrl", "shift", "alt", "opt",
    ]

    /// Lower-cased words of a label: letters only, apostrophes dropped ("Don't" → "dont"), a leading
    /// "1." and keyboard hints ("⌘⏎", "(Y)") fall away.
    static func words(_ label: String) -> [String] {
        let lower = label.lowercased()
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "'", with: "")
        return lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
    }

    /// Sorts a button label (its title, description or value) into allow / always / deny / other.
    public static func classify(_ label: String) -> PermissionButtonKind {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // A question ("Allow Claude to run this command?") is the prompt's text, even inside a button.
        guard !trimmed.isEmpty, trimmed.count <= maxLabel, !trimmed.hasSuffix("?") else { return .other }
        var list = words(trimmed)
        // Key hints at either end: "Allow (Enter)", "Esc Deny", "Allow ⌘ Return".
        while list.count > 1, let last = list.last, keyHintWords.contains(last) { list.removeLast() }
        while list.count > 1, keyHintWords.contains(list[0]) { list.removeFirst() }
        // "Y Yes" / "N No" style shortcut letters in front of the label.
        if list.count > 1, list[0].count == 1, list[0] != "a" { list.removeFirst() }
        guard let first = list.first else { return .other }
        let joined = list.joined(separator: " ")

        if denyFirstWords.contains(first) || denyPhrases.contains(where: { joined.hasPrefix($0) }) {
            return .deny
        }
        let firstTwo = Array(list.prefix(2))
        let leadsWithAllow = allowWords.contains(first)
            || (firstTwo.count == 2 && alwaysWords.contains(firstTwo[0]) && allowWords.contains(firstTwo[1]))
        let padded = " " + joined + " "
        let saysAlways = list.contains(where: { alwaysWords.contains($0) })
            || alwaysPhrases.contains(where: { padded.contains(" " + $0 + " ") })
        if leadsWithAllow { return saysAlways ? .allowAlways : .allow }
        // "Für diese Sitzung erlauben": the allow word comes last.
        if saysAlways, list.contains(where: { allowWords.contains($0) && $0 != "si" }) { return .allowAlways }
        return .other
    }

    /// Which of several buttons of one kind to press, by their accessibility roles (document order):
    /// a real button over a menu item, over a radio button (pressing a radio button only selects it);
    /// the first of the best. nil for none.
    public static func preferredIndex(roles: [String]) -> Int? {
        func rank(_ role: String) -> Int {
            switch role {
            case "AXButton": return 0
            case "AXMenuItem": return 1
            case "AXRadioButton": return 2
            default: return 3
            }
        }
        return roles.indices.min { rank(roles[$0]) < rank(roles[$1]) }
    }

    /// A prompt needs a way to allow and a way to deny.
    public static func isPrompt(_ kinds: [PermissionButtonKind]) -> Bool {
        kinds.contains(where: { $0.isAllow }) && kinds.contains(.deny)
    }

    /// Skip a prompt from the app when a hook request came in within `window` seconds of it.
    public static func isDuplicate(promptSeenAt: Date, lastHookRequestAt: Date?,
                                   window: TimeInterval = hookOverlap) -> Bool {
        guard let lastHookRequestAt else { return false }
        return abs(promptSeenAt.timeIntervalSince(lastHookRequestAt)) <= window
    }

    /// Whether the app's prompt and a hook request ask for the same thing, by what they are about
    /// (the app may shorten it or show only the file name).
    public static func asksTheSame(_ app: PermissionRequestInfo, _ hook: PermissionRequestInfo) -> Bool {
        func plain(_ text: String) -> String { String(text.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let shown = plain(app.detail)
        let asked = plain(hook.detail)
        guard shown.count >= 4, asked.count >= 4 else { return !shown.isEmpty && shown == asked }
        return shown.contains(asked) || asked.contains(shown)
    }

    /// Whether they could be the same request: also when the app's text says nothing certain.
    public static func mayAskTheSame(_ app: PermissionRequestInfo, _ hook: PermissionRequestInfo) -> Bool {
        app.toolName.isEmpty || app.toolName == hook.toolName || asksTheSame(app, hook)
    }

    /// A running clock ("12s", "1m 05s", "0:42"). It changes all the time, so it can't be part of what
    /// identifies a prompt.
    static func isClock(_ line: String) -> Bool {
        line.range(of: #"^\(?(\d+(:\d{2})+|(\d+([.,]\d+)?\s?(h|m|min|s|sec|secs|seconds)\s?)+)( ago)?\)?$"#,
                   options: .regularExpression) != nil
    }

    /// Identifies one prompt across polls: its buttons and what it asks about.
    public static func signature(buttonLabels: [String], info: PermissionRequestInfo) -> String {
        (buttonLabels + [info.toolName, info.detail]).joined(separator: "\u{1F}")
    }

    static let knownTools = [
        "Bash", "Edit", "MultiEdit", "Write", "Read", "WebFetch", "WebSearch", "Glob", "Grep",
        "NotebookEdit", "Task", "Agent", "Skill", "TodoWrite", "ExitPlanMode", "AskUserQuestion",
    ]

    /// Builds a request summary from the texts around the app's prompt (document order).
    /// - Parameter buttonLabels: the prompt's own buttons, left out of the texts.
    public static func summary(texts: [String], buttonLabels: [String] = []) -> PermissionRequestInfo {
        let labels = Set(buttonLabels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var lines: [String] = []
        for text in texts {
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !labels.contains(line.lowercased()), lines.last != line,
                  !isClock(line) else { continue }
            lines.append(line)
            if lines.count >= 24 { break }
        }

        var tool = ""
        var server: String?
        var mcpTool: String?
        var detail: String?

        // "Bash(npm test)" / "Bash: npm test" / "Bash" / "mcp__github__create_issue"
        for line in lines {
            if let range = line.range(of: #"mcp__[A-Za-z0-9_\-]+"#, options: .regularExpression) {
                tool = String(line[range])
                let parts = tool.dropFirst(5).components(separatedBy: "__")
                if parts.count >= 2 {
                    server = parts[0]
                    mcpTool = parts.dropFirst().joined(separator: "__")
                }
                break
            }
            if let name = knownTools.first(where: { line == $0 }) {
                tool = name
                break
            }
            if let name = knownTools.first(where: { line.hasPrefix($0 + "(") && line.hasSuffix(")") }) {
                tool = name
                detail = String(line.dropFirst(name.count + 1).dropLast())
                break
            }
            if let name = knownTools.first(where: { line.hasPrefix($0 + ": ") }) {
                tool = name
                detail = String(line.dropFirst(name.count + 2))
                break
            }
        }

        let isProse: (String) -> Bool = { line in
            guard let last = line.last else { return true }
            return ".?!:".contains(last) || line.lowercased().hasPrefix("claude ")
                || line.lowercased().hasPrefix("allow claude")
        }
        let question = lines.first(where: { $0.hasSuffix("?") }) ?? lines.first(where: { isProse($0) && $0.count > 12 })

        if tool.isEmpty, let question {
            tool = guessTool(question.lowercased())
        }
        let candidates = lines.filter { $0 != tool && $0 != question && !($0.hasPrefix(tool + "(") && !tool.isEmpty) }
        if detail == nil {
            if tool == "WebFetch" || tool.isEmpty {
                detail = candidates.first(where: { $0.contains("://") })
                if detail != nil, tool.isEmpty { tool = "WebFetch" }
            }
            if detail == nil {
                detail = candidates.first(where: { !isProse($0) && $0.count > 1 }) ?? candidates.max(by: { $0.count < $1.count })
            }
        }
        if tool.isEmpty { tool = guessTool(lines.joined(separator: " ").lowercased()) }

        let shownDetail = PermissionRequestInfo.clip(detail ?? "", PermissionRequestInfo.maxDetail)
        let title = title(tool: tool, detail: detail ?? "", server: server, mcpTool: mcpTool)
        var description = question.map { PermissionRequestInfo.clip($0, 200) }
        if description == shownDetail || description == title { description = nil }
        return PermissionRequestInfo(sessionId: sessionId, cwd: nil, toolName: tool, mcpServer: server,
                                     title: title, detail: shownDetail, description: description)
    }

    /// Which tool a sentence like "Allow Claude to run this command?" is about ("" if unclear).
    static func guessTool(_ lower: String) -> String {
        let padded = " " + lower.split(whereSeparator: { !$0.isLetter }).joined(separator: " ") + " "
        func has(_ words: [String]) -> Bool { words.contains { padded.contains(" " + $0 + " ") } }
        if has(["fetch", "fetching", "abrufen"]) { return "WebFetch" }
        if has(["search the web", "searching the web", "web search", "websuche"]) { return "WebSearch" }
        if has(["edit", "edits", "editing", "modify", "bearbeiten", "ändern"]) { return "Edit" }
        if has(["write", "writing", "create", "creating", "schreiben", "erstellen"]) { return "Write" }
        if has(["read", "reading", "lesen"]) { return "Read" }
        if has(["run", "running", "execute", "command", "bash", "ausführen", "befehl"]) { return "Bash" }
        return ""
    }

    static func title(tool: String, detail: String, server: String?, mcpTool: String?) -> String {
        func file(_ path: String) -> String {
            let first = path.split(separator: "\n").first.map(String.init) ?? path
            let name = URL(fileURLWithPath: first).lastPathComponent
            return name.isEmpty ? first : name
        }
        let looksLikePath = detail.contains("/") && !detail.contains(" ")
        switch tool {
        case "":
            return "this action"
        case "Edit", "MultiEdit", "NotebookEdit":
            return looksLikePath ? "Edit · " + file(detail) : "Edit"
        case "Write", "Read":
            return looksLikePath ? tool + " · " + file(detail) : tool
        case "WebFetch":
            if let host = URL(string: detail)?.host { return "Fetch · " + host }
            return "Fetch"
        case "WebSearch":
            return "Web search"
        default:
            if let server, let mcpTool { return server + " · " + mcpTool }
            return tool
        }
    }
}

/// Reports an app prompt once it was seen in `sightingsNeeded` polls in a row, and its end as soon as
/// a poll no longer sees it.
public struct DesktopPermissionDebounce: Sendable {
    public enum Change: Equatable, Sendable {
        case none
        case appeared(String)
        case gone(String)
    }

    public var sightingsNeeded: Int
    /// The prompt that was reported as there.
    public private(set) var shown: String?
    private var candidate: String?
    private var sightings = 0

    public init(sightingsNeeded: Int = 2) {
        self.sightingsNeeded = sightingsNeeded
    }

    /// - Parameter signature: the prompt this poll saw, nil for none.
    public mutating func observe(_ signature: String?) -> Change {
        if let shown, signature != shown {
            self.shown = nil
            candidate = signature
            sightings = signature == nil ? 0 : 1
            return .gone(shown)
        }
        guard let signature else {
            candidate = nil
            sightings = 0
            return .none
        }
        if signature == shown { return .none }
        if signature == candidate {
            sightings += 1
        } else {
            candidate = signature
            sightings = 1
        }
        guard sightings >= sightingsNeeded else { return .none }
        shown = signature
        candidate = nil
        sightings = 0
        return .appeared(signature)
    }
}
