import Foundation

/// What little Claude should be doing right now.
public enum Activity: String, Equatable, Sendable {
    /// Claude is generating or running tools somewhere.
    case thinking
    /// Claude Code is blocked on a permission prompt.
    case waiting
    /// Nothing is running, but something happened recently.
    case idle
    /// Nothing has happened for a while.
    case sleeping
}

/// Everything that can make Claude "busy".
public enum ActivitySource: Hashable, Sendable {
    case claudeCode(String) // session id
    case notchChat
    case webChat // claude.ai in the notch
    case desktopApp
    case focusTimer
}

/// A Claude Code session seen through hooks, for the sessions card.
public struct SessionInfo: Equatable, Sendable, Identifiable {
    public let id: String
    public var project: String
    public var state: Activity
    public var detail: String?
    public var since: Date
    public var lastEvent: Date
}

/// Merges every busy signal into one `Activity`. Pure value type: time is always passed in.
public struct ActivityTracker: Sendable {
    struct Entry: Equatable, Sendable {
        var state: Activity // .thinking or .waiting
        var detail: String?
        var since: Date
        var updated: Date
        /// Tools started (PreToolUse) without a matching finish yet.
        var openTools = 0
    }

    /// Seconds without any activity before Claude falls asleep.
    public var sleepAfter: TimeInterval
    /// A Claude Code session that stays "busy" this long without any event is treated as dead.
    public var staleAfter: TimeInterval
    /// Like `staleAfter`, but while a tool is still running (a long Bash, a subagent, ...): no hook
    /// fires until it finishes, so give it much longer before calling the session dead.
    public var toolStaleAfter: TimeInterval = 3600
    /// Forces sleep (focus-timer break) unless something is actually running.
    public var forceSleep = false
    /// Hook events whose cwd starts with one of these are ignored (the notch chat's own CLI runs).
    public var ignoredCwdPrefixes: [String] = []

    public private(set) var sessions: [String: SessionInfo] = [:]
    public private(set) var lastActive: Date
    private var entries: [ActivitySource: Entry] = [:]

    public init(sleepAfter: TimeInterval = 45, staleAfter: TimeInterval = 600, now: Date = Date()) {
        self.sleepAfter = sleepAfter
        self.staleAfter = staleAfter
        self.lastActive = now
    }

    // MARK: Input

    public mutating func apply(_ event: HookEvent, at now: Date) {
        if let cwd = event.cwd, ignoredCwdPrefixes.contains(where: { !$0.isEmpty && cwd.hasPrefix($0) }) {
            return
        }
        lastActive = now
        let source = ActivitySource.claudeCode(event.sessionId)
        var session = sessions[event.sessionId]
            ?? SessionInfo(id: event.sessionId, project: event.projectName, state: .idle,
                           detail: nil, since: now, lastEvent: now)
        session.project = event.projectName
        session.lastEvent = now

        switch event.kind {
        case .sessionStart, .waitingForInput, .stop:
            entries[source] = nil
        case .promptSubmitted:
            // A new turn: anything still "open" from an interrupted one is gone.
            mark(source, .thinking, detail: "Thinking", openTools: 0, at: now)
        case .subagentStop:
            mark(source, .thinking, detail: "Thinking", at: now)
        case .toolStarted(let tool):
            mark(source, .thinking, detail: tool, openTools: (entries[source]?.openTools ?? 0) + 1, at: now)
        case .toolFinished:
            mark(source, .thinking, detail: "Thinking", openTools: max(0, (entries[source]?.openTools ?? 0) - 1), at: now)
        case .preCompact:
            mark(source, .thinking, detail: "Compacting", at: now)
        case .permissionRequest:
            mark(source, .waiting, detail: "Needs permission", at: now)
        case .permissionAnswered(let tool):
            mark(source, .thinking, detail: tool, at: now)
        case .sessionEnd:
            entries[source] = nil
            sessions[event.sessionId] = nil
            return
        case .other:
            if var entry = entries[source] {
                entry.updated = now
                entries[source] = entry
            }
        }

        if let entry = entries[source] {
            session.state = entry.state
            session.detail = entry.detail
            session.since = entry.since
        } else {
            session.state = .idle
            session.detail = nil
        }
        sessions[event.sessionId] = session
    }

    public mutating func setBusy(_ source: ActivitySource, _ busy: Bool, detail: String? = nil, at now: Date) {
        lastActive = now
        if busy {
            mark(source, .thinking, detail: detail, at: now)
        } else {
            entries[source] = nil
        }
    }

    /// Counts as activity (wakes Claude up) without making him busy.
    public mutating func poke(at now: Date) {
        lastActive = now
    }

    /// Drops sessions and entries that have been silent for too long.
    public mutating func prune(at now: Date) {
        for (source, entry) in entries where isStale(source, entry, now) {
            entries[source] = nil
        }
        for (id, session) in sessions where entries[.claudeCode(id)] == nil
            && now.timeIntervalSince(session.lastEvent) > staleAfter * 3 {
            sessions[id] = nil
        }
        for (id, var session) in sessions where session.state != .idle && entries[.claudeCode(id)] == nil {
            session.state = .idle
            session.detail = nil
            sessions[id] = session
        }
    }

    // MARK: Output

    public func activity(at now: Date) -> Activity {
        let live = liveEntries(now)
        if live.contains(where: { $0.state == .waiting }) { return .waiting }
        if live.contains(where: { $0.state == .thinking }) { return .thinking }
        if forceSleep { return .sleeping }
        return now.timeIntervalSince(lastActive) >= sleepAfter ? .sleeping : .idle
    }

    /// Short label for the live activity, e.g. "Bash" or "Thinking".
    public func detail(at now: Date) -> String? {
        let live = liveEntries(now)
        let waiting = live.filter { $0.state == .waiting }
        let pool = waiting.isEmpty ? live : waiting
        return pool.max(by: { $0.updated < $1.updated })?.detail
    }

    /// When the current busy stretch started (earliest running source).
    public func busySince(at now: Date) -> Date? {
        liveEntries(now).map(\.since).min()
    }

    public func isBusy(_ source: ActivitySource) -> Bool {
        entries[source] != nil
    }

    /// Sessions sorted busy-first, then most recent.
    public func sortedSessions() -> [SessionInfo] {
        sessions.values.sorted { a, b in
            let ra = a.state == .idle ? 1 : 0
            let rb = b.state == .idle ? 1 : 0
            if ra != rb { return ra < rb }
            return a.lastEvent > b.lastEvent
        }
    }

    // MARK: Private

    private mutating func mark(_ source: ActivitySource, _ state: Activity, detail: String?,
                               openTools: Int? = nil, at now: Date) {
        let old = entries[source]
        entries[source] = Entry(state: state, detail: detail, since: old?.since ?? now, updated: now,
                                openTools: openTools ?? old?.openTools ?? 0)
    }

    /// Only hook-driven sessions can go stale (a crashed CLI never says "stop"). Sources set with
    /// `setBusy` (desktop app, notch chat, focus timer) stay busy until they say otherwise.
    private func isStale(_ source: ActivitySource, _ entry: Entry, _ now: Date) -> Bool {
        guard case .claudeCode = source else { return false }
        let limit = entry.openTools > 0 ? max(staleAfter, toolStaleAfter) : staleAfter
        return now.timeIntervalSince(entry.updated) > limit
    }

    private func liveEntries(_ now: Date) -> [Entry] {
        entries.filter { !isStale($0.key, $0.value, now) }.map(\.value)
    }
}

// MARK: - Claude desktop app

/// Recognises the "stop" button the Claude apps show while a reply is being generated.
public enum StopButtonLabel {
    static let stopWords: Set<String> = ["stop", "stopp", "stoppen", "anhalten", "arrêter", "arreter",
                                         "detener", "parar", "interrompi", "interrompre", "fermare"]
    /// Other things that can be "stopped" in a chat window and must not count as Claude working.
    static let unrelated = ["dictat", "diktat", "record", "aufnahme", "voice", "sprach", "listen",
                            "audio", "shar", "teilen", "video", "camera", "screen"]

    /// - Parameter label: the button's description, title and help joined together.
    public static func matches(_ label: String) -> Bool {
        let lower = label.lowercased()
        guard !lower.isEmpty, !unrelated.contains(where: { lower.contains($0) }) else { return false }
        let words = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        if words.contains(where: { stopWords.contains($0) }) { return true }
        // "Cancel response", "Cancel compaction", ...
        return words.contains("cancel") && (lower.contains("respon") || lower.contains("generat") || lower.contains("compact"))
    }
}

/// Smooths what the desktop-app watcher sees into a steady busy flag.
public struct DesktopBusyFilter: Sendable {
    public enum Observation: Sendable {
        /// The stop button is there.
        case busy
        /// The window was searched and no stop button was found.
        case idle
        /// The app runs but its window can't be inspected right now (another desktop/Space,
        /// fullscreen elsewhere, accessibility call failed): keep what we knew.
        case hidden
        /// The app isn't running (or accessibility is off).
        case gone
    }

    /// Consecutive `.idle` polls before reporting idle (a single missed search is common).
    public var missesToIdle: Int
    /// Gives up on a busy state that has been `.hidden` for this long.
    public var maxHidden: TimeInterval
    public private(set) var busy = false
    private var misses = 0
    private var hiddenSince: Date?

    public init(missesToIdle: Int = 2, maxHidden: TimeInterval = 3600) {
        self.missesToIdle = missesToIdle
        self.maxHidden = maxHidden
    }

    @discardableResult
    public mutating func observe(_ observation: Observation, at now: Date) -> Bool {
        switch observation {
        case .busy:
            busy = true
            misses = 0
            hiddenSince = nil
        case .idle:
            hiddenSince = nil
            misses = min(misses + 1, missesToIdle)
            if misses >= missesToIdle { busy = false }
        case .hidden:
            let since = hiddenSince ?? now
            hiddenSince = since
            if busy && now.timeIntervalSince(since) > maxHidden { busy = false }
        case .gone:
            busy = false
            misses = 0
            hiddenSince = nil
        }
        return busy
    }
}
