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
    }

    /// Seconds without any activity before Claude falls asleep.
    public var sleepAfter: TimeInterval
    /// A Claude Code session that stays "busy" this long without any event is treated as dead.
    public var staleAfter: TimeInterval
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
        case .promptSubmitted, .subagentStop:
            mark(source, .thinking, detail: "Thinking", at: now)
        case .toolStarted(let tool):
            mark(source, .thinking, detail: tool, at: now)
        case .toolFinished:
            mark(source, .thinking, detail: "Thinking", at: now)
        case .preCompact:
            mark(source, .thinking, detail: "Compacting", at: now)
        case .permissionRequest:
            mark(source, .waiting, detail: "Needs permission", at: now)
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
        for (id, session) in sessions where now.timeIntervalSince(session.lastEvent) > staleAfter * 3 {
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

    private mutating func mark(_ source: ActivitySource, _ state: Activity, detail: String?, at now: Date) {
        let since = entries[source]?.since ?? now
        entries[source] = Entry(state: state, detail: detail, since: since, updated: now)
    }

    private func isStale(_ source: ActivitySource, _ entry: Entry, _ now: Date) -> Bool {
        guard case .claudeCode = source else { return false }
        return now.timeIntervalSince(entry.updated) > staleAfter
    }

    private func liveEntries(_ now: Date) -> [Entry] {
        entries.filter { !isStale($0.key, $0.value, now) }.map(\.value)
    }
}
