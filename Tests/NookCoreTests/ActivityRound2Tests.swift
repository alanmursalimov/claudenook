import XCTest
@testable import NookCore

final class ActivityRound2Tests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 2_000_000)

    // MARK: setBusy sources never time out

    func testDesktopAppStaysThinkingWhileBusy() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.setBusy(.desktopApp, true, detail: "Claude app", at: t0)
        for hours in [0.0, 0.5, 2, 10] {
            let now = t0 + hours * 3600
            tracker.prune(at: now)
            XCTAssertEqual(tracker.activity(at: now), .thinking, "after \(hours) h")
            XCTAssertEqual(tracker.detail(at: now), "Claude app")
            XCTAssertEqual(tracker.busySince(at: now), t0)
        }
        tracker.setBusy(.desktopApp, false, at: t0 + 36_000)
        XCTAssertEqual(tracker.activity(at: t0 + 36_000), .idle)
    }

    func testNotchChatStaysThinkingWhileBusy() {
        var tracker = ActivityTracker(staleAfter: 600, now: t0)
        tracker.setBusy(.notchChat, true, detail: "Claude", at: t0)
        tracker.prune(at: t0 + 5000)
        XCTAssertEqual(tracker.activity(at: t0 + 5000), .thinking)
    }

    // MARK: Long-running tools

    func testLongToolKeepsSessionThinking() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "s", cwd: "/p"), at: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s"), at: t0 + 2)
        // A 20-minute Bash: no hook fires meanwhile.
        for offset in [300.0, 700, 1200] {
            tracker.prune(at: t0 + offset)
            XCTAssertEqual(tracker.activity(at: t0 + offset), .thinking, "at +\(offset) s")
            XCTAssertEqual(tracker.detail(at: t0 + offset), "Bash")
            XCTAssertEqual(tracker.sessions["s"]?.state, .thinking)
        }
        tracker.apply(HookEvent(kind: .toolFinished("Bash"), sessionId: "s"), at: t0 + 1202)
        XCTAssertEqual(tracker.activity(at: t0 + 1202), .thinking)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s"), at: t0 + 1210)
        XCTAssertEqual(tracker.activity(at: t0 + 1210), .idle)
    }

    func testRunningToolStillGoesStaleEventually() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.toolStaleAfter = 3600
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s"), at: t0)
        XCTAssertEqual(tracker.activity(at: t0 + 3599), .thinking)
        XCTAssertEqual(tracker.activity(at: t0 + 3601), .sleeping)
        tracker.prune(at: t0 + 3601)
        XCTAssertNotEqual(tracker.sessions["s"]?.state, .thinking) // idle, or dropped as long silent
        XCTAssertFalse(tracker.isBusy(.claudeCode("s")))
    }

    func testFinishedToolsUseNormalStaleness() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Read"), sessionId: "s"), at: t0)
        tracker.apply(HookEvent(kind: .toolFinished("Read"), sessionId: "s"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 600), .thinking)
        XCTAssertEqual(tracker.activity(at: t0 + 602), .sleeping)
    }

    func testNestedToolsCountUntilAllFinish() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        // A subagent (Task) runs tools of its own under the same session.
        tracker.apply(HookEvent(kind: .toolStarted("Task"), sessionId: "s"), at: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s"), at: t0 + 1)
        tracker.apply(HookEvent(kind: .toolFinished("Bash"), sessionId: "s"), at: t0 + 2)
        // Task is still open, so a long quiet stretch is fine.
        XCTAssertEqual(tracker.activity(at: t0 + 1500), .thinking)
        tracker.apply(HookEvent(kind: .toolFinished("Task"), sessionId: "s"), at: t0 + 1500)
        XCTAssertEqual(tracker.activity(at: t0 + 2099), .thinking)
        XCTAssertEqual(tracker.activity(at: t0 + 2101), .sleeping)
    }

    func testNewPromptForgetsInterruptedTools() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s"), at: t0)
        // Interrupted with Esc: no PostToolUse, no Stop. Then a new prompt.
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "s"), at: t0 + 10)
        XCTAssertEqual(tracker.activity(at: t0 + 609), .thinking)
        XCTAssertEqual(tracker.activity(at: t0 + 611), .sleeping)
    }

    func testPermissionWhileToolOpenKeepsCount() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s"), at: t0)
        tracker.apply(HookEvent(kind: .permissionRequest(nil), sessionId: "s"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 1000), .waiting)
    }

    func testBusySessionCardIsNotDropped() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.toolStaleAfter = 7200
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "s", cwd: "/p"), at: t0)
        tracker.prune(at: t0 + 1900) // past staleAfter * 3
        XCTAssertNotNil(tracker.sessions["s"])
        XCTAssertEqual(tracker.sessions["s"]?.state, .thinking)
    }

    func testIdleSessionCardIsDroppedAfterAWhile() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .stop, sessionId: "s", cwd: "/p"), at: t0)
        tracker.prune(at: t0 + 1801)
        XCTAssertNil(tracker.sessions["s"])
    }

    // MARK: Desktop app stop button

    func testStopButtonLabels() {
        for label in ["Stop response", "Stop generating", "stop", "Stop", "Antwort stoppen", "Stopp",
                      "Arrêter la réponse", "Cancel compaction", "Stop response Stop response"] {
            XCTAssertTrue(StopButtonLabel.matches(label), label)
        }
        for label in ["", "Send message", "Stop dictation", "Stop recording", "Stop sharing", "Nonstop",
                      "Stopwatch", "Cancel", "Copy", "Retry"] {
            XCTAssertFalse(StopButtonLabel.matches(label), label)
        }
    }

    // MARK: Desktop busy filter

    func testFilterNeedsTwoMissesToGoIdle() {
        var filter = DesktopBusyFilter()
        XCTAssertTrue(filter.observe(.busy, at: t0))
        XCTAssertTrue(filter.observe(.idle, at: t0 + 1.5))
        XCTAssertTrue(filter.observe(.busy, at: t0 + 3))
        XCTAssertTrue(filter.observe(.idle, at: t0 + 4.5))
        XCTAssertFalse(filter.observe(.idle, at: t0 + 6))
        XCTAssertFalse(filter.observe(.idle, at: t0 + 7.5))
    }

    func testFilterKeepsStateWhileHidden() {
        var filter = DesktopBusyFilter(missesToIdle: 2, maxHidden: 3600)
        filter.observe(.busy, at: t0)
        // Switched to another desktop: the app's window can't be seen.
        XCTAssertTrue(filter.observe(.hidden, at: t0 + 2))
        XCTAssertTrue(filter.observe(.hidden, at: t0 + 1800))
        XCTAssertTrue(filter.observe(.busy, at: t0 + 1802))
        XCTAssertTrue(filter.observe(.hidden, at: t0 + 1803))
        XCTAssertTrue(filter.observe(.hidden, at: t0 + 1803 + 3600))
        XCTAssertFalse(filter.observe(.hidden, at: t0 + 1804 + 3600))
    }

    func testFilterHiddenDoesNotMakeIdleBusy() {
        var filter = DesktopBusyFilter()
        XCTAssertFalse(filter.observe(.hidden, at: t0))
        XCTAssertFalse(filter.observe(.idle, at: t0 + 1))
    }

    func testFilterGoneIsImmediate() {
        var filter = DesktopBusyFilter()
        filter.observe(.busy, at: t0)
        XCTAssertFalse(filter.observe(.gone, at: t0 + 1))
        // Misses reset: one miss after coming back busy isn't enough.
        filter.observe(.busy, at: t0 + 2)
        XCTAssertTrue(filter.observe(.idle, at: t0 + 3))
    }
}
