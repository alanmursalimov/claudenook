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
        /// Made by a subagent's permission request while the main turn had already ended.
        var subagentOnly = false
    }

    /// Work a Claude Code session keeps running after its turn: a background Bash, a Monitor, a subagent.
    struct BackgroundTask: Equatable, Sendable {
        var id: String?
        var kind: HookEvent.BackgroundKind
        var started: Date
        /// Last sign of life (subagents report every tool call; shells and monitors never do).
        var lastSeen: Date
        var deadline: Date?
    }

    /// Seconds without any activity before Claude falls asleep.
    public var sleepAfter: TimeInterval
    /// A Claude Code session that stays "busy" this long without any event is treated as dead.
    public var staleAfter: TimeInterval
    /// Like `staleAfter`, but while a tool is still running (a long Bash, a subagent, ...): no hook
    /// fires until it finishes, so give it much longer before calling the session dead.
    public var toolStaleAfter: TimeInterval = 3600
    /// Background work counts as running for at most this long without a sign of life, in case its
    /// end was never reported (a background Bash that finished while nobody looked).
    public var backgroundStaleAfter: TimeInterval = 1800
    /// Forces sleep (focus-timer break) unless something is actually running.
    public var forceSleep = false
    /// Hook events whose cwd starts with one of these are ignored (the notch chat's own CLI runs).
    public var ignoredCwdPrefixes: [String] = []

    public private(set) var sessions: [String: SessionInfo] = [:]
    public private(set) var lastActive: Date
    private var entries: [ActivitySource: Entry] = [:]
    /// Background work per session id.
    private var background: [String: [BackgroundTask]] = [:]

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
        let id = event.sessionId
        let source = ActivitySource.claudeCode(id)
        var session = sessions[id]
            ?? SessionInfo(id: id, project: event.projectName, state: .idle,
                           detail: nil, since: now, lastEvent: now)
        session.project = event.projectName
        session.lastEvent = now

        if let change = event.background { applyBackground(change, session: id, at: now) }
        // A subagent's own tool calls, permission prompts, ... (not its start / stop).
        var fromSubagent = false
        if let agentId = event.agentId, event.kind != .subagentStart, event.kind != .subagentStop {
            fromSubagent = true
            touchSubagent(agentId, session: id, at: now)
        }
        let existing = entries[source]
        // After the main turn ended, a background subagent's events must not restart it: the subagent
        // is counted as background work instead.
        let quietSubagent = fromSubagent && (existing?.subagentOnly ?? true)

        switch event.kind {
        case .sessionStart, .waitingForInput, .stop:
            entries[source] = nil
        case .promptSubmitted:
            // A new turn: anything still "open" from an interrupted one is gone.
            mark(source, .thinking, detail: "Thinking", openTools: 0, at: now)
        case .subagentStart, .subagentStop:
            if let existing, !existing.subagentOnly {
                mark(source, .thinking, detail: "Thinking", at: now)
            } else if event.kind == .subagentStop {
                entries[source] = nil
            }
        case .toolStarted(let tool):
            if quietSubagent { break }
            mark(source, .thinking, detail: tool, openTools: (existing?.openTools ?? 0) + 1, at: now)
        case .toolFinished:
            if quietSubagent {
                if existing != nil { entries[source] = nil }
                break
            }
            mark(source, .thinking, detail: "Thinking", openTools: max(0, (existing?.openTools ?? 0) - 1), at: now)
        case .preCompact:
            if quietSubagent { break }
            mark(source, .thinking, detail: "Compacting", at: now)
        case .permissionRequest:
            mark(source, .waiting, detail: "Needs permission", subagentOnly: quietSubagent, at: now)
        case .permissionAnswered(let tool):
            if quietSubagent {
                if existing != nil { entries[source] = nil }
                break
            }
            mark(source, .thinking, detail: tool, at: now)
        case .sessionEnd:
            entries[source] = nil
            background[id] = nil
            sessions[id] = nil
            return
        case .other:
            if var entry = existing {
                entry.updated = now
                entries[source] = entry
            }
        }

        sessions[id] = refreshed(session, at: now)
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
        for (id, tasks) in background {
            let live = tasks.filter { isLive($0, now) }
            background[id] = live.isEmpty ? nil : live
        }
        for (source, entry) in entries where isStale(source, entry, now) {
            entries[source] = nil
        }
        for (id, session) in sessions where entries[.claudeCode(id)] == nil && background[id] == nil
            && now.timeIntervalSince(session.lastEvent) > staleAfter * 3 {
            sessions[id] = nil
        }
        for (id, session) in sessions where entries[.claudeCode(id)] == nil {
            let updated = refreshed(session, at: now)
            if updated != session { sessions[id] = updated }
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
        if entries[source] != nil { return true }
        if case .claudeCode(let id) = source { return background[id]?.isEmpty == false }
        return false
    }

    /// Background tasks (shells, monitors, subagents) a session still has running.
    public func backgroundCount(session id: String, at now: Date) -> Int {
        background[id]?.filter { isLive($0, now) }.count ?? 0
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
                               openTools: Int? = nil, subagentOnly: Bool = false, at now: Date) {
        let old = entries[source]
        entries[source] = Entry(state: state, detail: detail, since: old?.since ?? now, updated: now,
                                openTools: openTools ?? old?.openTools ?? 0, subagentOnly: subagentOnly)
    }

    private mutating func applyBackground(_ change: HookEvent.BackgroundChange, session id: String, at now: Date) {
        var tasks = background[id] ?? []
        switch change {
        case .started(let kind, let taskId, let limit):
            if let taskId, let index = tasks.firstIndex(where: { $0.id == taskId }) {
                tasks[index].lastSeen = now
            } else {
                tasks.append(BackgroundTask(id: taskId, kind: kind, started: now, lastSeen: now,
                                            deadline: limit.map { now + $0 }))
            }
        case .ended(let ids):
            if ids.isEmpty {
                // Unknown which one: the oldest shell or monitor (subagents always name themselves).
                if let index = tasks.firstIndex(where: { $0.kind != .subagent }) { tasks.remove(at: index) }
            } else {
                let before = tasks.count
                tasks.removeAll { task in task.id.map(ids.contains) ?? false }
                // Started without an id we could read: let the end take one of the unnamed ones.
                if tasks.count == before, let index = tasks.firstIndex(where: { $0.id == nil }) {
                    tasks.remove(at: index)
                }
            }
        }
        background[id] = tasks.isEmpty ? nil : tasks
    }

    /// A subagent showed a sign of life. One we never saw start (hooks from before SubagentStart) is
    /// added, so it keeps counting after the main turn ends.
    private mutating func touchSubagent(_ agentId: String, session id: String, at now: Date) {
        var tasks = background[id] ?? []
        if let index = tasks.firstIndex(where: { $0.id == agentId }) {
            tasks[index].lastSeen = now
        } else {
            tasks.append(BackgroundTask(id: agentId, kind: .subagent, started: now, lastSeen: now, deadline: nil))
        }
        background[id] = tasks
    }

    private func isLive(_ task: BackgroundTask, _ now: Date) -> Bool {
        if let deadline = task.deadline, now >= deadline { return false }
        return now.timeIntervalSince(task.lastSeen) <= backgroundStaleAfter
    }

    /// The session card's state: its turn, else its background work, else idle.
    private func refreshed(_ session: SessionInfo, at now: Date) -> SessionInfo {
        var session = session
        if let entry = entries[.claudeCode(session.id)] {
            session.state = entry.state
            session.detail = entry.detail
            session.since = entry.since
        } else if let entry = backgroundEntry(session.id, now) {
            if session.state == .idle { session.since = entry.since }
            session.state = .thinking
            session.detail = entry.detail
        } else {
            session.state = .idle
            session.detail = nil
        }
        return session
    }

    /// A session's live background work as one busy entry.
    private func backgroundEntry(_ id: String, _ now: Date) -> Entry? {
        let live = (background[id] ?? []).filter { isLive($0, now) }
        guard let since = live.map(\.started).min(), let updated = live.map(\.lastSeen).max() else { return nil }
        let detail = live.allSatisfy { $0.kind == .subagent } ? "Subagent" : "Background"
        return Entry(state: .thinking, detail: detail, since: since, updated: updated)
    }

    /// Only hook-driven sessions can go stale (a crashed CLI never says "stop"). Sources set with
    /// `setBusy` (desktop app, notch chat, focus timer) stay busy until they say otherwise.
    private func isStale(_ source: ActivitySource, _ entry: Entry, _ now: Date) -> Bool {
        guard case .claudeCode = source else { return false }
        let limit = entry.openTools > 0 ? max(staleAfter, toolStaleAfter) : staleAfter
        return now.timeIntervalSince(entry.updated) > limit
    }

    private func liveEntries(_ now: Date) -> [Entry] {
        var live: [Entry] = []
        var covered = Set<String>()
        for (source, entry) in entries where !isStale(source, entry, now) {
            live.append(entry)
            if case .claudeCode(let id) = source { covered.insert(id) }
        }
        for id in background.keys where !covered.contains(id) {
            if let entry = backgroundEntry(id, now) { live.append(entry) }
        }
        return live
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
///
/// The app shows one view at a time (a chat, the Code tab, ...). A view that was busy and then went off
/// screen (you switched to the chat, or closed the window) keeps counting as busy: its reply or Code
/// session goes on. It stops counting once that view is seen again without a stop button, the app quits,
/// or `maxHidden` passes.
public struct DesktopBusyFilter: Sendable {
    public enum Observation: Sendable {
        /// The stop button is there.
        case busy
        /// The window was searched and no stop button was found.
        case idle
        /// The app runs but its window can't be inspected right now (another desktop/Space,
        /// fullscreen elsewhere, window closed, accessibility call failed): keep what we knew.
        case hidden
        /// The app isn't running (or accessibility is off).
        case gone
    }

    /// Consecutive `.idle` polls before reporting idle (a single missed search is common).
    public var missesToIdle: Int
    /// Gives up on a busy state that has been `.hidden` (or off screen) for this long.
    public var maxHidden: TimeInterval
    /// Same for a chat left while it was answering: replies end much sooner than Code sessions.
    public var maxChatOffscreen: TimeInterval = 600
    public private(set) var busy = false
    /// The view on screen has its stop button (allowing for single misses).
    private var visibleBusy = false
    private var misses = 0
    private var hiddenSince: Date?
    /// The view the stop button was last seen in, and the views the last poll saw.
    private var busyView: String?
    private var lastViews: [String] = []
    private var lastBusyAt: Date?
    /// Busy views that went off screen, with when they were last seen busy.
    private var offscreen: [String: Date] = [:]

    public init(missesToIdle: Int = 2, maxHidden: TimeInterval = 1800) {
        self.missesToIdle = missesToIdle
        self.maxHidden = maxHidden
    }

    /// - Parameter views: the views on screen (e.g. `viewKey(forURL:)` of each page in the window); for
    ///   `.busy`, the one with the stop button first. Empty if unknown: then only misses count.
    @discardableResult
    public mutating func observe(_ observation: Observation, views: [String] = [], at now: Date) -> Bool {
        offscreen = offscreen.filter { view, lastBusy in
            let limit = view.hasSuffix("/chat") ? min(maxHidden, maxChatOffscreen) : maxHidden
            return now.timeIntervalSince(lastBusy) <= limit
        }
        switch observation {
        case .busy:
            visibleBusy = true
            misses = 0
            hiddenSince = nil
            busyView = views.first
            lastViews = views
            lastBusyAt = now
            for view in views { offscreen[view] = nil }
        case .idle:
            hiddenSince = nil
            // Misses count per view: coming back to a view starts afresh.
            if views != lastViews { misses = 0 }
            lastViews = views
            if visibleBusy, let old = busyView, !views.isEmpty, !views.contains(old) {
                // You moved to another view: the busy one carries on off screen.
                offscreen[old] = lastBusyAt ?? now
                visibleBusy = false
                busyView = nil
                misses = 0
            } else {
                misses = min(misses + 1, missesToIdle)
                if misses >= missesToIdle {
                    visibleBusy = false
                    // Seen again, finished.
                    for view in views { offscreen[view] = nil }
                }
            }
        case .hidden:
            let since = hiddenSince ?? now
            hiddenSince = since
            if visibleBusy && now.timeIntervalSince(since) > maxHidden { visibleBusy = false }
        case .gone:
            visibleBusy = false
            misses = 0
            hiddenSince = nil
            busyView = nil
            lastViews = []
            offscreen = [:]
        }
        busy = visibleBusy || !offscreen.isEmpty
        return busy
    }

    /// A stable name for the part of the app a page URL shows: the chats, the Code tab, ... Every
    /// conversation in one part maps to the same name, so a URL that changes while a reply streams
    /// (a new chat getting its id) doesn't look like a switch.
    public static func viewKey(forURL url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let components = URLComponents(string: trimmed) else { return trimmed }
        func firstSegment(_ path: String) -> String {
            path.split(separator: "/").first.map { String($0).lowercased() } ?? ""
        }
        var base = components.host ?? components.scheme ?? ""
        var route = firstSegment(components.path)
        // A page that routes in its fragment ("index.html#/code/…").
        if let fragment = components.fragment, fragment.hasPrefix("/") {
            base += "/" + route
            route = firstSegment(fragment.split(separator: "?").first.map(String.init) ?? fragment)
        }
        let chatRoutes: Set<String> = ["", "new", "chat", "chats", "project", "projects", "recents"]
        return base + "/" + (chatRoutes.contains(route) ? "chat" : route)
    }
}
