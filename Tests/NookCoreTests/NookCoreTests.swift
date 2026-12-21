import XCTest
@testable import NookCore

final class HookEventTests: XCTestCase {
    func decode(_ json: String) -> HookEvent? { HookEvent.decode(Data(json.utf8)) }

    func testDecodesToolUse() {
        let e = decode(#"{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/Users/me/code/app","tool_name":"Bash","tool_input":{"command":"ls"}}"#)
        XCTAssertEqual(e?.kind, .toolStarted("Bash"))
        XCTAssertEqual(e?.sessionId, "s1")
        XCTAssertEqual(e?.projectName, "app")
    }

    func testNotificationKinds() {
        let permission = decode(#"{"hook_event_name":"Notification","session_id":"s","message":"Claude needs your permission to use Bash"}"#)
        XCTAssertEqual(permission?.kind, .permissionRequest("Claude needs your permission to use Bash"))
        let idle = decode(#"{"hook_event_name":"Notification","session_id":"s","message":"Claude is waiting for your input"}"#)
        XCTAssertEqual(idle?.kind, .waitingForInput("Claude is waiting for your input"))
        let typed = decode(#"{"hook_event_name":"Notification","session_id":"s","notification_type":"permission_prompt","message":"x"}"#)
        XCTAssertEqual(typed?.kind, .permissionRequest("x"))
    }

    func testRejectsGarbage() {
        XCTAssertNil(decode("not json"))
        XCTAssertNil(decode(#"{"session_id":"s"}"#))
        XCTAssertEqual(decode(#"{"hook_event_name":"Whatever"}"#)?.kind, .other("Whatever"))
    }
}

final class ActivityTrackerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testPromptToolStopCycle() {
        var tracker = ActivityTracker(sleepAfter: 45, now: t0)
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "a", cwd: "/x/proj"), at: t0)
        XCTAssertEqual(tracker.activity(at: t0), .thinking)
        XCTAssertEqual(tracker.detail(at: t0), "Thinking")

        tracker.apply(HookEvent(kind: .toolStarted("Edit"), sessionId: "a"), at: t0 + 5)
        XCTAssertEqual(tracker.detail(at: t0 + 5), "Edit")
        XCTAssertEqual(tracker.busySince(at: t0 + 5), t0)

        tracker.apply(HookEvent(kind: .stop, sessionId: "a"), at: t0 + 10)
        XCTAssertEqual(tracker.activity(at: t0 + 10), .idle)
        XCTAssertEqual(tracker.activity(at: t0 + 54), .idle)
        XCTAssertEqual(tracker.activity(at: t0 + 56), .sleeping)
        XCTAssertEqual(tracker.sessions["a"]?.state, .idle)
    }

    func testWaitingBeatsThinking() {
        var tracker = ActivityTracker(now: t0)
        tracker.setBusy(.notchChat, true, detail: "Opus 5.6", at: t0)
        tracker.apply(HookEvent(kind: .permissionRequest(nil), sessionId: "b"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 1), .waiting)
        XCTAssertEqual(tracker.detail(at: t0 + 1), "Needs permission")
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "b"), at: t0 + 2)
        XCTAssertEqual(tracker.activity(at: t0 + 2), .thinking)
    }

    func testIgnoresOwnChatSessions() {
        var tracker = ActivityTracker(now: t0)
        tracker.ignoredCwdPrefixes = ["/Users/me/Library/Application Support/ClaudeNook"]
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "c",
                                cwd: "/Users/me/Library/Application Support/ClaudeNook/chat"), at: t0)
        XCTAssertTrue(tracker.sessions.isEmpty)
        XCTAssertEqual(tracker.activity(at: t0), .idle)
    }

    func testStaleSessionsStopCounting() {
        var tracker = ActivityTracker(sleepAfter: 45, staleAfter: 600, now: t0)
        tracker.apply(HookEvent(kind: .promptSubmitted, sessionId: "d"), at: t0)
        XCTAssertEqual(tracker.activity(at: t0 + 599), .thinking)
        XCTAssertEqual(tracker.activity(at: t0 + 601), .sleeping)
        tracker.prune(at: t0 + 601)
        XCTAssertEqual(tracker.sessions["d"]?.state, .idle)
    }

    func testForceSleepYieldsToWork() {
        var tracker = ActivityTracker(now: t0)
        tracker.forceSleep = true
        XCTAssertEqual(tracker.activity(at: t0), .sleeping)
        tracker.setBusy(.desktopApp, true, at: t0)
        XCTAssertEqual(tracker.activity(at: t0), .thinking)
    }

    func testSessionEndRemovesSession() {
        var tracker = ActivityTracker(now: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Read"), sessionId: "e"), at: t0)
        tracker.apply(HookEvent(kind: .sessionEnd, sessionId: "e"), at: t0 + 1)
        XCTAssertNil(tracker.sessions["e"])
        XCTAssertEqual(tracker.activity(at: t0 + 1), .idle)
    }
}

final class StreamJSONTests: XCTestCase {
    func testParsesTypicalLines() {
        XCTAssertEqual(StreamJSONParser.parse(line: #"{"type":"system","subtype":"init","session_id":"abc","model":"claude-opus-5-6","tools":[]}"#),
                       .started(sessionId: "abc", model: "claude-opus-5-6"))
        XCTAssertEqual(StreamJSONParser.parse(line: #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}},"session_id":"abc"}"#),
                       .textDelta("Hel"))
        XCTAssertEqual(StreamJSONParser.parse(line: #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}}"#),
                       .thinking)
        XCTAssertEqual(StreamJSONParser.parse(line: #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"},{"type":"text","text":"!"}]},"session_id":"abc"}"#),
                       .assistantText("Hello!"))
        XCTAssertEqual(StreamJSONParser.parse(line: #"{"type":"result","subtype":"success","is_error":false,"result":"Hello!","session_id":"abc"}"#),
                       .result(text: "Hello!", isError: false, sessionId: "abc"))
        XCTAssertEqual(StreamJSONParser.parse(line: #"{"type":"result","subtype":"error_during_execution","session_id":"abc"}"#),
                       .result(text: nil, isError: true, sessionId: "abc"))
        XCTAssertEqual(StreamJSONParser.parse(line: "garbage"), .ignored)
        XCTAssertEqual(StreamJSONParser.parse(line: ""), .ignored)
    }

    func testLineBufferSplitsAcrossChunks() {
        var buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("{\"a\":1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(buffer.append(Data(":2}\n\n".utf8)), ["{\"b\":2}", ""])
        XCTAssertEqual(buffer.append(Data("tail".utf8)), [])
        XCTAssertEqual(buffer.flush(), "tail")
        XCTAssertNil(buffer.flush())
    }
}

final class ScreenContextTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testDesktopWhenNoWindows() {
        let windows = [
            WindowSnapshot(bounds: CGRect(x: 0, y: 0, width: 1512, height: 37), layer: 24, ownerPID: 1, ownerName: "Window Server"),
            WindowSnapshot(bounds: CGRect(x: 0, y: 900, width: 1512, height: 82), layer: 0, ownerPID: 2, ownerName: "Dock"),
            WindowSnapshot(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), layer: 0, ownerPID: 3, ownerName: "Tiny"),
        ]
        XCTAssertEqual(ScreenContextClassifier.classify(screen: screen, systemFullScreen: false, menuBarVisible: true,
                                                        windows: windows, ownPID: 99), .desktop)
    }

    func testWindowedAndFullscreen() {
        let zoomed = WindowSnapshot(bounds: CGRect(x: 0, y: 37, width: 1512, height: 945), layer: 0, ownerPID: 5, ownerName: "Safari")
        XCTAssertEqual(ScreenContextClassifier.classify(screen: screen, systemFullScreen: false, menuBarVisible: true,
                                                        windows: [zoomed], ownPID: 99), .windowed)
        XCTAssertEqual(ScreenContextClassifier.classify(screen: screen, systemFullScreen: false, menuBarVisible: false,
                                                        windows: [zoomed], ownPID: 99), .fullscreen)
        XCTAssertEqual(ScreenContextClassifier.classify(screen: screen, systemFullScreen: true, menuBarVisible: true,
                                                        windows: [zoomed], ownPID: 99), .fullscreen)
    }

    func testIgnoresOwnWindowsAndOtherScreens() {
        let own = WindowSnapshot(bounds: CGRect(x: 400, y: 0, width: 600, height: 300), layer: 0, ownerPID: 99)
        let elsewhere = WindowSnapshot(bounds: CGRect(x: 1600, y: 0, width: 800, height: 600), layer: 0, ownerPID: 7)
        XCTAssertEqual(ScreenContextClassifier.classify(screen: screen, systemFullScreen: false, menuBarVisible: true,
                                                        windows: [own, elsewhere], ownPID: 99), .desktop)
    }
}

final class MascotBrainTests: XCTestCase {
    let notch = 660.0...852.0

    func world(_ context: ScreenContext, _ activity: Activity) -> MascotWorld {
        MascotWorld(width: 1512, notch: notch, context: context, activity: activity)
    }

    func run(_ brain: inout MascotBrain, _ world: MascotWorld, seconds: Double, seed: UInt64 = 1) {
        var rng = SeededRandom(seed: seed)
        for _ in 0..<Int(seconds * 30) { brain.step(dt: 1.0 / 30, world: world, rng: &rng) }
    }

    func testEdgePosesFollowActivity() {
        // Work happens at the spot right of the notch: he runs there first, then types.
        var brain = MascotBrain(x: 200)
        run(&brain, world(.windowed, .thinking), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .run)
        run(&brain, world(.windowed, .thinking), seconds: 10)
        XCTAssertEqual(brain.state.pose, .type)
        XCTAssertEqual(brain.state.x, brain.spot(in: world(.windowed, .thinking)), accuracy: 0.001)
        run(&brain, world(.windowed, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .sleep)
        run(&brain, world(.fullscreen, .waiting), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .wave)
    }

    func testNeverWalksBehindTheNotch() {
        var brain = MascotBrain(x: 300)
        var rng = SeededRandom(seed: 42)
        let w = world(.windowed, .idle)
        for _ in 0..<(30 * 600) {
            brain.step(dt: 1.0 / 30, world: w, rng: &rng)
            let x = brain.state.x
            XCTAssertFalse(x > notch.lowerBound - brain.halfWidth && x < notch.upperBound + brain.halfWidth,
                           "walked into the notch at x=\(x)")
            XCTAssertGreaterThanOrEqual(x, brain.margin + brain.halfWidth)
            XCTAssertLessThanOrEqual(x, 1512 - brain.margin - brain.halfWidth)
        }
    }

    func testFallsAsleepOnBoardThenLandsOnWindow() {
        var brain = MascotBrain(x: 300)
        run(&brain, world(.desktop, .thinking), seconds: 10)
        run(&brain, world(.desktop, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .hoverSleep)
        // A window reaches the menu bar under him: he gets off the board and sleeps on its edge.
        run(&brain, world(.windowed, .sleeping), seconds: 3)
        XCTAssertEqual(brain.state.pose, .sleep)
    }

    func testDesktopHoverAndHang() {
        var brain = MascotBrain(x: 300)
        // Flies over to the spot right of the notch to work there.
        run(&brain, world(.desktop, .thinking), seconds: 10)
        XCTAssertEqual(brain.state.pose, .hoverType)
        XCTAssertEqual(brain.state.x, brain.spot(in: world(.desktop, .thinking)), accuracy: 10)
        run(&brain, world(.desktop, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .hoverSleep)

        // Idle on the desktop: eventually he flies to the notch and drops down on a thread.
        var sawHang = false
        var rng = SeededRandom(seed: 7)
        let idle = world(.desktop, .idle)
        for _ in 0..<(30 * 300) {
            brain.step(dt: 1.0 / 30, world: idle, rng: &rng)
            if brain.state.pose == .hang {
                sawHang = true
                XCTAssertEqual(brain.state.x, idle.notchCenter, accuracy: 0.001)
                XCTAssertEqual(brain.state.thread, brain.maxThread, accuracy: 0.001)
                break
            }
        }
        XCTAssertTrue(sawHang)

        // Falls asleep while hanging: stays on the thread.
        run(&brain, world(.desktop, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .hangSleep)

        // Starts working: climbs up first, then types on the hoverboard.
        run(&brain, world(.desktop, .thinking), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .hangClimb)
        run(&brain, world(.desktop, .thinking), seconds: 3)
        XCTAssertEqual(brain.state.pose, .hoverType)
        XCTAssertEqual(brain.state.thread, 0)
    }

    func testMovesOutWhenTheNotchGrows() {
        // (Working now happens at the spot right of the notch, so this uses a pose that stays put.)
        var brain = MascotBrain(x: 600)
        run(&brain, world(.windowed, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .sleep)
        XCTAssertEqual(brain.state.x, 600, accuracy: 0.001)
        // The notch widens to 560...952 and hides him completely: he pops out at the nearer side.
        var wide = world(.windowed, .sleeping)
        wide.notch = 560...952
        run(&brain, wide, seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .sleep)
        XCTAssertLessThanOrEqual(brain.state.x, 560 - brain.halfWidth)
    }

    func testContextSwitchResetsThread() {
        var brain = MascotBrain(x: 756)
        brain.state.pose = .hang
        brain.state.thread = 44
        run(&brain, world(.windowed, .idle), seconds: 0.1)
        XCTAssertEqual(brain.state.thread, 0)
        XCTAssertFalse(brain.state.pose.isHanging)
        // He was under the notch: snapped out to a walkable spot.
        XCTAssertFalse(brain.state.x > notch.lowerBound && brain.state.x < notch.upperBound)
    }
}

final class HookSettingsTests: XCTestCase {
    func testInstallKeepsOtherHooksAndIsIdempotent() {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]],
        ]
        let first = HookSettingsMerger.install(into: existing, port: 47823)
        XCTAssertEqual(first.added.count, HookSettingsMerger.events.count + 1, "events + PermissionRequest")
        XCTAssertTrue(HookSettingsMerger.isInstalled(first.settings))
        XCTAssertEqual(first.settings["model"] as? String, "opus")

        let second = HookSettingsMerger.install(into: first.settings, port: 47823)
        let stop = (second.settings["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]]
        XCTAssertEqual(stop?.count, 2, "user hook + exactly one of ours")

        let pre = (second.settings["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]
        XCTAssertEqual(pre?.first?["matcher"] as? String, "*")

        let removed = HookSettingsMerger.uninstall(from: second.settings)
        XCTAssertEqual(removed.removed, HookSettingsMerger.events.count + 1)
        XCTAssertFalse(HookSettingsMerger.isInstalled(removed.settings))
        let hooks = removed.settings["hooks"] as? [String: Any]
        XCTAssertEqual(hooks?.keys.sorted(), ["Stop"])
        XCTAssertEqual(removed.settings["model"] as? String, "opus")
    }

    func testUninstallFromEmpty() {
        let result = HookSettingsMerger.uninstall(from: [:])
        XCTAssertEqual(result.removed, 0)
        XCTAssertNil(result.settings["hooks"])
    }

    func testCommandRoundTripsThroughJSON() throws {
        let installed = HookSettingsMerger.install(into: [:], port: 5000).settings
        let data = try JSONSerialization.data(withJSONObject: installed)
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(HookSettingsMerger.isInstalled(back))
        XCTAssertTrue(HookSettingsMerger.command(port: 5000).contains("127.0.0.1:5000/hook"))
    }
}

final class HTTPRequestTests: XCTestCase {
    func testParsesInPieces() {
        let body = #"{"hook_event_name":"Stop"}"#
        let raw = "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let data = Data(raw.utf8)
        XCTAssertEqual(HTTPRequest.parse(data.prefix(20)), .incomplete)
        XCTAssertEqual(HTTPRequest.parse(data.dropLast(3)), .incomplete)
        guard case .complete(let request) = HTTPRequest.parse(data) else { return XCTFail() }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/hook")
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), body)
    }

    func testNoBodyAndInvalid() {
        guard case .complete(let request) = HTTPRequest.parse(Data("GET /health HTTP/1.1\r\n\r\n".utf8)) else { return XCTFail() }
        XCTAssertEqual(request.path, "/health")
        XCTAssertTrue(request.body.isEmpty)
        XCTAssertEqual(HTTPRequest.parse(Data("NONSENSE\r\n\r\n".utf8)), .invalid)
        XCTAssertEqual(HTTPRequest.parse(Data("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n".utf8)), .invalid)
    }
}

final class MiscTests: XCTestCase {
    func testSegments() {
        let text = "Here:\n```swift\nlet a = 1\n```\nDone."
        XCTAssertEqual(MessageFormatter.segments(text), [
            .text("Here:"), .code(language: "swift", code: "let a = 1"), .text("Done."),
        ])
        XCTAssertEqual(MessageFormatter.segments("x\n```\nstill streaming"), [
            .text("x"), .code(language: nil, code: "still streaming"),
        ])
    }

    func testFocusTimer() {
        let t0 = Date(timeIntervalSince1970: 0)
        var timer = FocusTimer(focusLength: 10, restLength: 5)
        timer.start(at: t0)
        XCTAssertEqual(timer.remaining(at: t0 + 4), 6)
        XCTAssertFalse(timer.tick(at: t0 + 9))
        XCTAssertTrue(timer.tick(at: t0 + 10))
        XCTAssertEqual(timer.phase, .rest)
        XCTAssertEqual(timer.completedRounds, 1)
        XCTAssertTrue(timer.tick(at: t0 + 15))
        XCTAssertEqual(timer.phase, .focus)
        XCTAssertTrue(timer.tick(at: t0 + 100))
        XCTAssertEqual(timer.remaining(at: t0 + 100), 5)
    }

    func testCPUAndElapsed() {
        let a = CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
        let b = CPUTicks(user: 150, system: 75, idle: 925, nice: 0)
        XCTAssertEqual(CPUTicks.usage(from: a, to: b), 0.5, accuracy: 0.0001)
        XCTAssertEqual(CPUTicks.usage(from: a, to: a), 0)
        XCTAssertEqual(Elapsed.string(7), "0:07")
        XCTAssertEqual(Elapsed.string(750), "12:30")
        XCTAssertEqual(Elapsed.string(3723), "1:02:03")
    }

    func testModels() {
        XCTAssertEqual(ClaudeModel.named("nope").id, ClaudeModel.defaultID)
        XCTAssertEqual(Set(ClaudeModel.all.map(\.id)).count, ClaudeModel.all.count)
    }

    func testSavedModelMigration() {
        XCTAssertEqual(ClaudeModel.migrated(nil), ClaudeModel.defaultID)
        XCTAssertEqual(ClaudeModel.migrated("claude-opus-5-5"), "claude-opus-5-6")
        XCTAssertEqual(ClaudeModel.migrated("claude-sonnet-5-5"), "claude-sonnet-5-6")
        for model in ClaudeModel.all { XCTAssertEqual(ClaudeModel.migrated(model.id), model.id) }
    }
}
