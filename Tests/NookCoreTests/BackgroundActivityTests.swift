import XCTest
@testable import NookCore

final class BackgroundActivityTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 3_000_000)

    private func event(_ json: String) -> HookEvent {
        guard let event = HookEvent.decode(Data(json.utf8)) else {
            XCTFail("didn't decode: \(json)")
            return HookEvent(kind: .other("?"), sessionId: "?")
        }
        return event
    }

    private func backgroundBash(_ session: String = "s", id: String = "b1") -> HookEvent {
        event(#"{"hook_event_name":"PostToolUse","session_id":"\#(session)","tool_name":"Bash","tool_input":{"command":"npm test","run_in_background":true},"tool_response":{"stdout":"","backgroundTaskId":"\#(id)"}}"#)
    }

    // MARK: Decoding

    func testDecodesBackgroundBash() {
        XCTAssertEqual(backgroundBash().background, .started(.shell, id: "b1", limit: nil))
        // A plain Bash starts nothing.
        let plain = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"a"}}"#)
        XCTAssertNil(plain.background)
        // A command that moved to the background at its timeout says so in its response only.
        let moved = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"Bash","tool_input":{"command":"make"},"tool_response":{"backgroundTaskId":"b9"}}"#)
        XCTAssertEqual(moved.background, .started(.shell, id: "b9", limit: nil))
        // A failed launch starts nothing.
        let failed = event(#"{"hook_event_name":"PostToolUseFailure","session_id":"s","tool_name":"Bash","tool_input":{"command":"x","run_in_background":true}}"#)
        XCTAssertNil(failed.background)
        XCTAssertEqual(failed.kind, .toolFinished("Bash"))
    }

    func testDecodesMonitorAndStops() {
        let monitor = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"Monitor","tool_input":{"command":"tail -f log","timeout_ms":120000},"tool_response":{"taskId":"m1"}}"#)
        XCTAssertEqual(monitor.background, .started(.monitor, id: "m1", limit: 120))
        let persistent = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"Monitor","tool_input":{"command":"x","timeout_ms":1000,"persistent":true},"tool_response":{}}"#)
        XCTAssertEqual(persistent.background, .started(.monitor, id: nil, limit: nil))

        let stop = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"TaskStop","tool_input":{"task_id":"b1"}}"#)
        XCTAssertEqual(stop.background, .ended(["b1"]))
        let kill = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"KillShell","tool_input":{"shell_id":"b2"}}"#)
        XCTAssertEqual(kill.background, .ended(["b2"]))

        let done = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"TaskOutput","tool_input":{"task_id":"b1"},"tool_response":{"task":{"status":"completed"}}}"#)
        XCTAssertEqual(done.background, .ended(["b1"]))
        let running = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"BashOutput","tool_input":{"bash_id":"b1"},"tool_response":{"status":"running"}}"#)
        XCTAssertNil(running.background)
    }

    func testDecodesSubagentsAndTheirEvents() {
        let start = event(#"{"hook_event_name":"SubagentStart","session_id":"s","agent_id":"a1","agent_type":"Explore"}"#)
        XCTAssertEqual(start.kind, .subagentStart)
        XCTAssertEqual(start.background, .started(.subagent, id: "a1", limit: nil))
        let stop = event(#"{"hook_event_name":"SubagentStop","session_id":"s","agent_id":"a1"}"#)
        XCTAssertEqual(stop.background, .ended(["a1"]))
        let tool = event(#"{"hook_event_name":"PreToolUse","session_id":"s","agent_id":"a1","tool_name":"Read","tool_input":{}}"#)
        XCTAssertEqual(tool.agentId, "a1")
        XCTAssertNil(tool.background)
        // The Agent tool itself doesn't count twice: SubagentStart does.
        let agent = event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"Agent","tool_input":{"prompt":"x","run_in_background":true},"tool_response":{"agentId":"a1"}}"#)
        XCTAssertNil(agent.background)
    }

    func testTaskNotificationPrompt() {
        let prompt = "<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>t</tool-use-id>\n<status>completed</status>\n<summary>done</summary>\n</task-notification>\n<task-notification>\n<task-id>b2</task-id>\n<status>running</status>\n</task-notification>"
        XCTAssertEqual(HookEvent.finishedTaskIds(inNotification: prompt), ["b1"])
        XCTAssertEqual(HookEvent.finishedTaskIds(inNotification: "Please fix the <status>completed</status> bug"), [])

        let json: [String: Any] = ["hook_event_name": "UserPromptSubmit", "session_id": "s", "prompt": prompt]
        let data = try! JSONSerialization.data(withJSONObject: json)
        let decoded = HookEvent.decode(data)
        XCTAssertEqual(decoded?.kind, .promptSubmitted)
        XCTAssertEqual(decoded?.background, .ended(["b1"]))
    }

    func testPermissionRequestCarriesAgentId() {
        let info = PermissionRequestInfo.decode(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s","agent_id":"a1","tool_name":"Bash","tool_input":{"command":"ls"}}"#.utf8))
        XCTAssertEqual(info?.agentId, "a1")
    }

    // MARK: Tracker

    func testBackgroundBashKeepsWorkingAfterStop() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "s", cwd: "/p"), at: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s"), at: t0 + 1)
        tracker.apply(backgroundBash(), at: t0 + 2)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 5)
        for offset in [10.0, 300, 1200] {
            tracker.prune(at: t0 + offset)
            XCTAssertEqual(tracker.activity(at: t0 + offset), .thinking, "at +\(offset) s")
        }
        XCTAssertEqual(tracker.detail(at: t0 + 60), "Background")
        XCTAssertEqual(tracker.sessions["s"]?.state, .thinking)
        XCTAssertEqual(tracker.sessions["s"]?.detail, "Background")
        XCTAssertEqual(tracker.backgroundCount(session: "s", at: t0 + 60), 1)

        // Claude is woken by the task's report and finishes its turn: nothing left running.
        let report: [String: Any] = ["hook_event_name": "UserPromptSubmit", "session_id": "s",
                                     "prompt": "<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n</task-notification>"]
        tracker.apply(HookEvent.decode(try! JSONSerialization.data(withJSONObject: report))!, at: t0 + 1300)
        XCTAssertEqual(tracker.activity(at: t0 + 1300), .thinking)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 1310)
        XCTAssertEqual(tracker.activity(at: t0 + 1310), .idle)
        tracker.prune(at: t0 + 1311)
        XCTAssertEqual(tracker.sessions["s"]?.state, .idle)
    }

    func testBackgroundWorkEndsWithTaskStop() {
        var tracker = ActivityTracker(now: t0)
        tracker.apply(backgroundBash(id: "b1"), at: t0)
        tracker.apply(backgroundBash(id: "b2"), at: t0 + 1)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 2)
        tracker.apply(event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"TaskStop","tool_input":{"task_id":"b1"}}"#), at: t0 + 10)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 11)
        XCTAssertEqual(tracker.activity(at: t0 + 12), .thinking, "b2 still runs")
        tracker.apply(event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"TaskOutput","tool_input":{"task_id":"b2"},"tool_response":{"status":"failed"}}"#), at: t0 + 20)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 21)
        XCTAssertEqual(tracker.activity(at: t0 + 21), .idle)
    }

    func testBackgroundWorkHasASafetyTimeout() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.backgroundStaleAfter = 1800
        tracker.apply(backgroundBash(), at: t0)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 1799), .thinking)
        // Later turns don't extend a shell nobody heard from.
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "s"), at: t0 + 1700)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 1710)
        XCTAssertEqual(tracker.activity(at: t0 + 1799), .thinking)
        XCTAssertNotEqual(tracker.activity(at: t0 + 1801), .thinking)
        tracker.prune(at: t0 + 1801)
        XCTAssertEqual(tracker.sessions["s"]?.state, .idle)
        XCTAssertFalse(tracker.isBusy(.claudeCode("s")))
    }

    func testMonitorUsesItsOwnTimeout() {
        var tracker = ActivityTracker(now: t0)
        tracker.apply(event(#"{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"Monitor","tool_input":{"command":"x","timeout_ms":300000},"tool_response":{"taskId":"m1"}}"#), at: t0)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 299), .thinking)
        XCTAssertNotEqual(tracker.activity(at: t0 + 301), .thinking)
    }

    func testBackgroundSubagentKeepsWorkingUntilItStops() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "s"), at: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Agent"), sessionId: "s"), at: t0 + 1)
        tracker.apply(event(#"{"hook_event_name":"SubagentStart","session_id":"s","agent_id":"a1"}"#), at: t0 + 2)
        tracker.apply(HookEvent(kind: .toolFinished("Agent"), sessionId: "s"), at: t0 + 3)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 4)
        XCTAssertEqual(tracker.activity(at: t0 + 5), .thinking)
        XCTAssertEqual(tracker.detail(at: t0 + 5), "Subagent")

        // Its own tool calls keep it alive without restarting the main turn.
        for step in 1...5 {
            let at = t0 + Double(step) * 1000
            tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s", agentId: "a1"), at: at)
            tracker.apply(HookEvent(kind: .toolFinished("Bash"), sessionId: "s", agentId: "a1"), at: at + 1)
            XCTAssertEqual(tracker.activity(at: at + 2), .thinking)
            XCTAssertEqual(tracker.detail(at: at + 2), "Subagent")
        }
        tracker.apply(event(#"{"hook_event_name":"SubagentStop","session_id":"s","agent_id":"a1"}"#), at: t0 + 5010)
        XCTAssertEqual(tracker.activity(at: t0 + 5010), .idle)
        XCTAssertEqual(tracker.sessions["s"]?.state, .idle)
    }

    func testSubagentWithoutStartEventStillCounts() {
        // Hooks from before SubagentStart: the subagent's first tool call adds it.
        var tracker = ActivityTracker(now: t0)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Read"), sessionId: "s", agentId: "a1"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 2), .thinking)
        tracker.apply(HookEvent(kind: .subagentStop, sessionId: "s", agentId: "a1", background: .ended(["a1"])), at: t0 + 3)
        XCTAssertEqual(tracker.activity(at: t0 + 3), .idle, "no phantom turn after the subagent stops")
    }

    func testSubagentPermissionAfterMainTurn() {
        var tracker = ActivityTracker(now: t0)
        tracker.apply(HookEvent(kind: .subagentStart, sessionId: "s", agentId: "a1", background: .started(.subagent, id: "a1", limit: nil)), at: t0)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 1)
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s", agentId: "a1"), at: t0 + 2)
        tracker.apply(HookEvent(kind: .permissionRequest(nil), sessionId: "s", agentId: "a1"), at: t0 + 3)
        XCTAssertEqual(tracker.activity(at: t0 + 3), .waiting)
        tracker.apply(HookEvent(kind: .permissionAnswered("Bash"), sessionId: "s", agentId: "a1"), at: t0 + 4)
        XCTAssertEqual(tracker.activity(at: t0 + 4), .thinking)
        XCTAssertEqual(tracker.detail(at: t0 + 4), "Subagent")
        tracker.apply(HookEvent(kind: .subagentStop, sessionId: "s", agentId: "a1", background: .ended(["a1"])), at: t0 + 5)
        XCTAssertEqual(tracker.activity(at: t0 + 5), .idle)
    }

    func testForegroundSubagentStillCountsTools() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "s"), at: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Agent"), sessionId: "s"), at: t0 + 1)
        tracker.apply(HookEvent(kind: .subagentStart, sessionId: "s", agentId: "a1", background: .started(.subagent, id: "a1", limit: nil)), at: t0 + 2)
        tracker.apply(HookEvent(kind: .toolStarted("Grep"), sessionId: "s", agentId: "a1"), at: t0 + 3)
        XCTAssertEqual(tracker.detail(at: t0 + 3), "Grep")
        tracker.apply(HookEvent(kind: .toolFinished("Grep"), sessionId: "s", agentId: "a1"), at: t0 + 4)
        tracker.apply(HookEvent(kind: .subagentStop, sessionId: "s", agentId: "a1", background: .ended(["a1"])), at: t0 + 5)
        tracker.apply(HookEvent(kind: .toolFinished("Agent"), sessionId: "s"), at: t0 + 6)
        XCTAssertEqual(tracker.activity(at: t0 + 7), .thinking)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 8)
        XCTAssertEqual(tracker.activity(at: t0 + 8), .idle)
    }

    func testSessionEndDropsBackgroundWork() {
        var tracker = ActivityTracker(now: t0)
        tracker.apply(backgroundBash(), at: t0)
        tracker.apply(HookEvent(kind: .sessionEnd, sessionId: "s"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 2), .idle)
        XCTAssertNil(tracker.sessions["s"])
    }

    func testBackgroundSessionCardIsKept() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .subagentStart, sessionId: "s", cwd: "/p", agentId: "a1",
                                background: .started(.subagent, id: "a1", limit: nil)), at: t0)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s", cwd: "/p"), at: t0 + 1)
        tracker.prune(at: t0 + 1000)
        XCTAssertEqual(tracker.sessions["s"]?.state, .thinking)
        XCTAssertEqual(tracker.sessions["s"]?.since, t0)
    }

    // MARK: Hook install

    func testOlderInstallWithoutSubagentStartIsOutdated() throws {
        let fresh = HookSettingsMerger.install(into: [:], port: 47823)
        XCTAssertTrue(fresh.added.contains("SubagentStart"))
        XCTAssertTrue(fresh.added.contains("PostToolUseFailure"))
        XCTAssertTrue(HookSettingsMerger.isCurrent(fresh.settings, port: 47823))

        var old = fresh.settings
        var hooks = try XCTUnwrap(old["hooks"] as? [String: Any])
        hooks["SubagentStart"] = nil
        old["hooks"] = hooks
        XCTAssertTrue(HookSettingsMerger.isInstalled(old))
        XCTAssertFalse(HookSettingsMerger.isCurrent(old, port: 47823))
        XCTAssertTrue(HookSettingsMerger.isCurrent(HookSettingsMerger.install(into: old, port: 47823).settings, port: 47823))
    }

    // MARK: Desktop app views

    func testViewKeys() {
        XCTAssertEqual(DesktopBusyFilter.viewKey(forURL: "https://claude.ai/new"), "claude.ai/chat")
        XCTAssertEqual(DesktopBusyFilter.viewKey(forURL: "https://claude.ai/chat/123"), "claude.ai/chat")
        XCTAssertEqual(DesktopBusyFilter.viewKey(forURL: "https://claude.ai/code/abc?x=1"), "claude.ai/code")
        XCTAssertEqual(DesktopBusyFilter.viewKey(forURL: "app://local/index.html#/code/s1"), "local/index.html/code")
        XCTAssertEqual(DesktopBusyFilter.viewKey(forURL: "app://local/index.html#/chat/1"), "local/index.html/chat")
        XCTAssertNil(DesktopBusyFilter.viewKey(forURL: " "))
    }

    func testSwitchingAwayKeepsTheBusyViewBusy() {
        var filter = DesktopBusyFilter(missesToIdle: 2, maxHidden: 1800)
        let code = "claude.ai/code", chat = "claude.ai/chat"
        XCTAssertTrue(filter.observe(.busy, views: [code], at: t0))
        // You switch to the chat: no stop button there, but the Code session goes on.
        XCTAssertTrue(filter.observe(.idle, views: [chat], at: t0 + 1.5))
        XCTAssertTrue(filter.observe(.idle, views: [chat], at: t0 + 600))
        // Close the window: still running.
        XCTAssertTrue(filter.observe(.hidden, at: t0 + 700))
        // Back in the Code tab, finished: idle after the usual two misses.
        XCTAssertTrue(filter.observe(.idle, views: [code], at: t0 + 800))
        XCTAssertFalse(filter.observe(.idle, views: [code], at: t0 + 801.5))
    }

    func testOffscreenViewTimesOut() {
        var filter = DesktopBusyFilter(missesToIdle: 2, maxHidden: 1800)
        filter.observe(.busy, views: ["claude.ai/code"], at: t0)
        XCTAssertTrue(filter.observe(.idle, views: ["claude.ai/chat"], at: t0 + 2))
        XCTAssertTrue(filter.observe(.idle, views: ["claude.ai/chat"], at: t0 + 1799))
        XCTAssertFalse(filter.observe(.idle, views: ["claude.ai/chat"], at: t0 + 1801))
    }

    func testChatLeftWhileAnsweringTimesOutSooner() {
        var filter = DesktopBusyFilter(missesToIdle: 2, maxHidden: 1800)
        filter.maxChatOffscreen = 600
        filter.observe(.busy, views: ["claude.ai/chat"], at: t0)
        XCTAssertTrue(filter.observe(.idle, views: ["claude.ai/code"], at: t0 + 2))
        XCTAssertTrue(filter.observe(.idle, views: ["claude.ai/code"], at: t0 + 599))
        XCTAssertFalse(filter.observe(.idle, views: ["claude.ai/code"], at: t0 + 601))
    }

    func testSameViewFinishingGoesIdle() {
        var filter = DesktopBusyFilter()
        filter.observe(.busy, views: ["claude.ai/chat"], at: t0)
        // A shell page next to the content doesn't count as a switch.
        XCTAssertTrue(filter.observe(.idle, views: ["claude.ai/chat", "file/index.html"], at: t0 + 1.5))
        XCTAssertFalse(filter.observe(.idle, views: ["claude.ai/chat", "file/index.html"], at: t0 + 3))
    }

    func testTwoBusyViews() {
        var filter = DesktopBusyFilter()
        filter.observe(.busy, views: ["claude.ai/code"], at: t0)
        filter.observe(.idle, views: ["claude.ai/chat"], at: t0 + 1)
        filter.observe(.busy, views: ["claude.ai/chat"], at: t0 + 2)
        // The chat's reply ends; the Code session is still off screen.
        filter.observe(.idle, views: ["claude.ai/chat"], at: t0 + 3)
        XCTAssertTrue(filter.observe(.idle, views: ["claude.ai/chat"], at: t0 + 4.5))
        XCTAssertFalse(filter.observe(.gone, at: t0 + 5), "quitting the app ends everything")
    }

    func testHiddenAfterClosingTheWindowKeepsBusy() {
        var filter = DesktopBusyFilter()
        filter.observe(.busy, views: ["claude.ai/code"], at: t0)
        XCTAssertTrue(filter.observe(.hidden, at: t0 + 2))
        XCTAssertTrue(filter.observe(.hidden, at: t0 + 1700))
        XCTAssertFalse(filter.observe(.hidden, at: t0 + 1803))
    }
}
