import XCTest
@testable import NookCore

final class TopSpansTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func spans(_ windows: [WindowSnapshot]) -> [ClosedRange<Double>] {
        ScreenContextClassifier.topSpans(screen: screen, windows: windows, menuBarHeight: 37, ownPID: 99)
    }

    func window(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, pid: Int32 = 5,
                owner: String? = "App", layer: Int = 0) -> WindowSnapshot {
        WindowSnapshot(bounds: CGRect(x: x, y: y, width: w, height: h), layer: layer, ownerPID: pid, ownerName: owner)
    }

    func testOnlyWindowsRightUnderTheMenuBar() {
        let result = spans([
            window(100, 37, 400, 500),          // top at the menu bar
            window(700, 42, 300, 300),          // a few points lower: still counts
            window(1100, 200, 300, 300),        // well below: no
            window(0, 900, 1512, 82, owner: "Dock"),
            window(1200, 37, 200, 400, pid: 99), // our own
            window(1300, 37, 60, 30),           // too small
            window(0, 0, 1512, 37, layer: 24),  // the menu bar itself
        ])
        XCTAssertEqual(result, [100...500, 700...1000])
    }

    func testMergesOverlapsAndClipsToTheScreen() {
        let result = spans([
            window(300, 37, 400, 500),
            window(200, 37, 200, 300),
            window(690, 40, 130, 300),
            window(1400, 37, 400, 300), // runs off the right edge
            window(-50, 37, 120, 400),  // starts left of the screen
        ])
        XCTAssertEqual(result, [0...70, 200...820, 1400...1512])
    }

    func testOtherScreensAndOffset() {
        let second = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let windows = [window(1612, 25, 800, 600), window(100, 37, 400, 500)]
        let result = ScreenContextClassifier.topSpans(screen: second, windows: windows, menuBarHeight: 25, ownPID: 99)
        XCTAssertEqual(result, [100...900])
    }
}

final class MascotRound2Tests: XCTestCase {
    let notch = 660.0...852.0

    func world(_ context: ScreenContext, _ activity: Activity, attention: MascotAttention = .none,
               ground: [ClosedRange<Double>]? = nil) -> MascotWorld {
        MascotWorld(width: 1512, notch: notch, context: context, activity: activity,
                    attention: attention, ground: ground)
    }

    func run(_ brain: inout MascotBrain, _ world: MascotWorld, seconds: Double, seed: UInt64 = 1,
             each: (MascotBrain) -> Void = { _ in }) {
        var rng = SeededRandom(seed: seed)
        for _ in 0..<Int(seconds * 30) {
            brain.step(dt: 1.0 / 30, world: world, rng: &rng)
            each(brain)
        }
    }

    // MARK: Roaming

    func testIdleWanderingStaysNearTheNotch() {
        for context in [ScreenContext.windowed, .fullscreen, .desktop] {
            var brain = MascotBrain(x: 700)
            brain.roam = 200
            let w = world(context, .idle)
            let roam = brain.roamRange(in: w)
            XCTAssertEqual(roam, 460...1052)
            run(&brain, w, seconds: 600, seed: 3) { b in
                XCTAssertGreaterThanOrEqual(b.state.x, roam.lowerBound - 0.001, "\(context)")
                XCTAssertLessThanOrEqual(b.state.x, roam.upperBound + 0.001, "\(context)")
            }
        }
    }

    func testRoamCentersOnTheScreenWithoutANotch() {
        var brain = MascotBrain(x: 100)
        brain.roam = 100
        let w = MascotWorld(width: 1000, notch: nil, context: .windowed, activity: .idle)
        XCTAssertEqual(brain.roamRange(in: w), 400...600)
        // Starting outside the range he heads back in, then stays.
        run(&brain, w, seconds: 60)
        run(&brain, w, seconds: 300, seed: 9) { b in
            XCTAssertGreaterThanOrEqual(b.state.x, 400 - 0.001)
            XCTAssertLessThanOrEqual(b.state.x, 600 + 0.001)
        }
    }

    // MARK: Running to the spot

    func testRunsToTheSpotWhenThinkingAndTypesThere() {
        var brain = MascotBrain(x: 1150)
        let w = world(.windowed, .thinking)
        let spot = brain.spot(in: w)
        XCTAssertEqual(spot, notch.upperBound + brain.halfWidth + brain.spotGap)
        var last = brain.state.x
        var sawRun = false
        run(&brain, w, seconds: 6) { b in
            // No teleporting: he moves at most one running step per frame.
            XCTAssertLessThanOrEqual(abs(b.state.x - last), b.runSpeed / 30 + 0.001)
            last = b.state.x
            if b.state.pose == .run { sawRun = true }
        }
        XCTAssertTrue(sawRun)
        XCTAssertEqual(brain.state.pose, .type)
        XCTAssertEqual(brain.state.x, spot, accuracy: 0.001)
        XCTAssertEqual(brain.state.facing, -1, "faces the notch")
    }

    func testRunsAroundTheNotchFromTheLeft() {
        var brain = MascotBrain(x: 300)
        let w = world(.windowed, .waiting)
        run(&brain, w, seconds: 10)
        XCTAssertEqual(brain.state.pose, .wave)
        XCTAssertEqual(brain.state.x, brain.spot(in: w), accuracy: 0.001)
    }

    func testFollowsTheSpotWhenTheNotchOpens() {
        var brain = MascotBrain(x: 900)
        run(&brain, world(.windowed, .thinking), seconds: 3)
        XCTAssertEqual(brain.state.pose, .type)
        // Widening to the left only (live activity while working): the spot stays, he keeps typing.
        var left = world(.windowed, .thinking)
        left.notch = 400...852
        run(&brain, left, seconds: 0.5)
        XCTAssertEqual(brain.state.pose, .type)
        XCTAssertEqual(brain.state.x, notch.upperBound + brain.halfWidth + brain.spotGap, accuracy: 0.001)
        // It grows a bit on the right, partly covering him: he runs (not jumps) to the new spot.
        var wider = world(.windowed, .thinking)
        wider.notch = 660...880
        var last = brain.state.x
        run(&brain, wider, seconds: 0.2) { b in
            XCTAssertEqual(b.state.pose, .run)
            XCTAssertLessThanOrEqual(abs(b.state.x - last), b.runSpeed / 30 + 0.001)
            last = b.state.x
        }
        run(&brain, wider, seconds: 3)
        XCTAssertEqual(brain.state.pose, .type)
        XCTAssertEqual(brain.state.x, brain.spot(in: wider), accuracy: 0.001)

        // The open panel covers him completely: he pops out on the spot's side, then runs the rest.
        var open = world(.windowed, .thinking)
        open.notch = 516...996
        run(&brain, open, seconds: 1.0 / 30)
        XCTAssertGreaterThanOrEqual(brain.state.x, 996 + brain.halfWidth)
        run(&brain, open, seconds: 3)
        XCTAssertEqual(brain.state.pose, .type)
        XCTAssertEqual(brain.state.x, brain.spot(in: open), accuracy: 0.001)
    }

    // MARK: Chat attention

    func testWatchesTheChatFromTheSpot() {
        var brain = MascotBrain(x: 1100)
        let chat = world(.windowed, .idle, attention: .chat(typing: false))
        run(&brain, chat, seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .run)
        run(&brain, chat, seconds: 5)
        XCTAssertEqual(brain.state.pose, .watch)
        XCTAssertEqual(brain.state.x, brain.spot(in: chat), accuracy: 0.001)
        XCTAssertEqual(brain.state.facing, -1)
        XCTAssertFalse(brain.state.typing)

        run(&brain, world(.windowed, .idle, attention: .chat(typing: true)), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .watch)
        XCTAssertTrue(brain.state.typing)

        // Claude starts answering: work beats watching, at the same spot.
        run(&brain, world(.windowed, .thinking, attention: .chat(typing: false)), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .type)

        // Chat closes and Claude is done: back to wandering.
        run(&brain, world(.windowed, .idle), seconds: 0.1)
        XCTAssertFalse([.watch, .type].contains(brain.state.pose))
    }

    func testOpeningTheChatWakesHimUp() {
        var brain = MascotBrain(x: 900)
        run(&brain, world(.windowed, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .sleep)
        run(&brain, world(.windowed, .sleeping, attention: .chat(typing: false)), seconds: 2)
        XCTAssertEqual(brain.state.pose, .watch)
    }

    func testWatchesFromTheHoverboardOnTheDesktop() {
        var brain = MascotBrain(x: 300)
        let chat = world(.desktop, .idle, attention: .chat(typing: true))
        run(&brain, chat, seconds: 10)
        XCTAssertEqual(brain.state.pose, .hoverWatch)
        XCTAssertEqual(brain.state.x, brain.spot(in: chat), accuracy: 0.001)
        XCTAssertTrue(brain.state.typing)
    }

    // MARK: Ground spans and the hoverboard

    func testOnlyWalksWhereThereIsAWindowUnderneath() {
        let ground = [100.0...500.0, 900.0...1300.0]
        let w = world(.windowed, .idle, ground: ground)
        var brain = MascotBrain(x: 700)
        var sawBoardUp = false, sawBoardDown = false, sawWalkOnSpan = false, sawHover = false
        run(&brain, w, seconds: 900, seed: 5) { b in
            let pose = b.state.pose
            if pose.isOnEdge {
                XCTAssertTrue(b.onGround(b.state.x, world: w), "\(pose) on thin air at x=\(b.state.x)")
                if pose == .walk { sawWalkOnSpan = true }
            }
            XCTAssertFalse(pose.isHanging, "no spider act when windowed")
            if pose == .boardUp { sawBoardUp = true }
            if pose == .boardDown { sawBoardDown = true }
            if pose.isHover { sawHover = true }
        }
        XCTAssertTrue(sawBoardUp)
        XCTAssertTrue(sawBoardDown)
        XCTAssertTrue(sawWalkOnSpan)
        XCTAssertTrue(sawHover)
    }

    func testStartsOffASpanOnTheHoverboard() {
        var brain = MascotBrain(x: 700)
        let w = world(.windowed, .idle, ground: [100...500])
        run(&brain, w, seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardUp)
        run(&brain, w, seconds: 1)
        XCTAssertTrue(brain.state.pose.isHover || brain.state.pose == .boardDown, "\(brain.state.pose)")
    }

    func testWorksOnAWindowOrOnTheBoardAtTheSpot() {
        // A window under the spot: lands and types on it.
        var brain = MascotBrain(x: 1200)
        let covered = world(.windowed, .thinking, ground: [700...1400])
        run(&brain, covered, seconds: 6)
        XCTAssertEqual(brain.state.pose, .type)

        // The window goes away: hops on the board and keeps typing in the air, no jump in x.
        let bare = world(.windowed, .thinking, ground: [])
        let x = brain.state.x
        run(&brain, bare, seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardUp)
        XCTAssertEqual(brain.state.x, x, accuracy: 0.001)
        run(&brain, bare, seconds: 1)
        XCTAssertEqual(brain.state.pose, .hoverType)

        // It comes back: gets off the board onto it.
        run(&brain, covered, seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardDown)
        run(&brain, covered, seconds: 1)
        XCTAssertEqual(brain.state.pose, .type)
    }

    func testRunsOffTheEndOfAWindowThenFlies() {
        var brain = MascotBrain(x: 300)
        let w = world(.windowed, .thinking, ground: [0...600])
        var poses: [MascotPose] = []
        var last = brain.state.x
        run(&brain, w, seconds: 15) { b in
            if poses.last != b.state.pose { poses.append(b.state.pose) }
            // Running and flying, never teleporting (he is never hidden behind the notch up in the air).
            XCTAssertLessThanOrEqual(abs(b.state.x - last), b.hoverRushSpeed / 30 + 0.001)
            last = b.state.x
        }
        XCTAssertEqual(poses, [.run, .boardUp, .hoverCruise, .hoverType])
        XCTAssertEqual(brain.state.x, brain.spot(in: w), accuracy: 10)
    }

    func testBoardTransitionsOnContextChange() {
        var brain = MascotBrain(x: 300)
        run(&brain, world(.windowed, .idle), seconds: 2)
        XCTAssertTrue(brain.state.pose.isOnEdge)

        // Windows close: onto the board.
        run(&brain, world(.desktop, .idle), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardUp)
        run(&brain, world(.desktop, .idle), seconds: 1)
        XCTAssertTrue(brain.state.pose.isHover)

        // A window opens under him: off the board.
        run(&brain, world(.windowed, .idle), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardDown)
        run(&brain, world(.windowed, .idle), seconds: 1)
        XCTAssertTrue(brain.state.pose.isOnEdge)

        // Fullscreen: always on the edge.
        run(&brain, world(.desktop, .idle), seconds: 2)
        XCTAssertTrue(brain.state.pose.isHover || brain.state.pose.isHanging || brain.state.pose == .boardUp)
        brain.state.pose = .hoverCruise
        brain.state.targetX = nil
        brain.state.arrive = nil
        brain.state.x = 300
        run(&brain, world(.fullscreen, .idle), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardDown)
        run(&brain, world(.fullscreen, .idle), seconds: 1)
        XCTAssertTrue(brain.state.pose.isOnEdge)
    }

    func testBoardPosesTakeTheirTime() {
        var brain = MascotBrain(x: 300)
        run(&brain, world(.windowed, .idle), seconds: 0.1)
        run(&brain, world(.desktop, .idle), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardUp)
        XCTAssertEqual(brain.state.duration, brain.boardDuration)
        XCTAssertGreaterThan(brain.state.progress, 0)
        XCTAssertLessThan(brain.state.progress, 0.3)
    }

    // MARK: The notch hiding him

    func testSnapsOutOnlyWhenCompletelyHidden() {
        var brain = MascotBrain(x: 640)
        run(&brain, world(.windowed, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.x, 640, accuracy: 0.001)

        // Partly covered: he stays put.
        var grown = world(.windowed, .sleeping)
        grown.notch = 630...852
        run(&brain, grown, seconds: 0.5)
        XCTAssertEqual(brain.state.x, 640, accuracy: 0.001)

        // Completely covered: out to the nearer side.
        grown.notch = 600...852
        run(&brain, grown, seconds: 0.1)
        XCTAssertEqual(brain.state.x, 600 - brain.halfWidth - 4, accuracy: 0.001)
        XCTAssertEqual(brain.state.pose, .sleep)
    }

    func testWalksOutWhenPartlyCovered() {
        var brain = MascotBrain(x: 640)
        run(&brain, world(.windowed, .idle), seconds: 0.1)
        brain.state.x = 640
        brain.state.pose = .walk
        brain.state.facing = 1
        brain.state.duration = 100
        var grown = world(.windowed, .idle)
        grown.notch = 630...852
        var last = brain.state.x
        run(&brain, grown, seconds: 3) { b in
            XCTAssertLessThanOrEqual(abs(b.state.x - last), b.walkSpeed * 1.4 / 30 + 0.001)
            last = b.state.x
        }
        XCTAssertLessThanOrEqual(brain.state.x, 630 - brain.halfWidth - 4 + 0.001)
    }

    // MARK: Anything goes

    func testSurvivesRandomWorldChangesAndSettlesAtTheSpot() {
        var rng = SeededRandom(seed: 2024)
        var brain = MascotBrain(x: 500)
        var offGroundFrames = 0
        let notches: [ClosedRange<Double>?] = [notch, 400...852, 516...996, nil]
        let grounds: [[ClosedRange<Double>]] = [[0...1512], [], [100...500], [700...1400], [0...600, 1000...1512]]
        for round in 0..<150 {
            func pick<T>(_ items: [T]) -> T { items[Int(rng.nextUnit() * Double(items.count)) % items.count] }
            let context = pick([ScreenContext.desktop, .windowed, .fullscreen])
            let activity = pick([Activity.thinking, .waiting, .idle, .sleeping])
            let attention = pick([MascotAttention.none, .chat(typing: false), .chat(typing: true)])
            let ground: [ClosedRange<Double>]? = context == .windowed ? pick(grounds) : nil
            var w = MascotWorld(width: 1512, notch: pick(notches), context: context, activity: activity,
                                attention: attention, ground: ground)
            if context != .desktop && w.notch == nil { w.notch = notch }
            let seconds = round % 3 == 0 ? 15.0 : rng.nextUnit() * 3
            run(&brain, w, seconds: seconds, seed: UInt64(round)) { b in
                XCTAssertTrue(b.state.x.isFinite)
                XCTAssertGreaterThanOrEqual(b.state.x, b.margin + b.halfWidth - 0.001)
                XCTAssertLessThanOrEqual(b.state.x, 1512 - b.margin - b.halfWidth + 0.001)
                if b.state.pose.isOnEdge && !b.onGround(b.state.x, world: w) {
                    offGroundFrames += 1
                    XCTAssertLessThanOrEqual(offGroundFrames, 1, "\(b.state.pose) stuck on thin air in \(w)")
                } else {
                    offGroundFrames = 0
                }
                if !b.state.pose.isHanging { XCTAssertEqual(b.state.thread, 0) }
                if context != .desktop { XCTAssertFalse(b.state.pose.isHanging) }
            }
            // Given time, work and chat always end up at the spot.
            if seconds >= 15, activity == .thinking || activity == .waiting || attention.isChat {
                XCTAssertEqual(brain.state.x, brain.spot(in: w), accuracy: brain.spotTolerance, "\(w)")
                let expected: MascotPose = activity == .thinking ? .type : activity == .waiting ? .wave : .watch
                XCTAssertEqual(brain.state.pose.grounded, expected, "\(w)")
            }
        }
    }
}
