import XCTest
@testable import NookCore

final class PerchTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func perches(_ windows: [WindowSnapshot]) -> [MascotPerch] {
        ScreenContextClassifier.perches(screen: screen, windows: windows, menuBarHeight: 37, ownPID: 99)
    }

    func window(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, pid: Int32 = 5,
                owner: String? = "App", layer: Int = 0) -> WindowSnapshot {
        WindowSnapshot(bounds: CGRect(x: x, y: y, width: w, height: h), layer: layer, ownerPID: pid, ownerName: owner)
    }

    func testTopsOfLowerWindows() {
        let result = perches([
            window(100, 300, 400, 300),           // a perch
            window(700, 37, 300, 500),            // right under the menu bar: a top span, not a perch
            window(1100, 60, 300, 300),           // too close to the menu bar to stand on
            window(200, 900, 600, 80),            // by the Dock
            window(900, 500, 300, 200, pid: 99),  // our own Settings window: a window like any other
            window(0, 900, 1512, 82, owner: "Dock", layer: 20),
        ])
        // (Its left end is behind the window at 700...1000, which is listed in front.)
        XCTAssertEqual(result, [MascotPerch(y: 300, span: 100...500), MascotPerch(y: 500, span: 1000...1200)])
    }

    func testOnlyTheVisiblePartsOfAnEdgeCount() {
        let result = perches([
            window(250, 200, 130, 400),            // in front, covers the middle of the edge below
            window(100, 300, 600, 300),            // its top at 300 is cut in two
            window(820, 420, 200, 200),            // in front of the next one, but starts below its top
            window(800, 400, 300, 300),
            window(900, 440, 100, 100),            // behind the one at 420: its top is hidden
            window(1200, 500, 200, 200),
            window(1150, 450, 400, 400),           // behind the one at 500 (listed later): does not hide it
        ])
        XCTAssertEqual(result, [
            MascotPerch(y: 200, span: 250...380),
            MascotPerch(y: 300, span: 100...250),
            MascotPerch(y: 300, span: 380...700),
            MascotPerch(y: 400, span: 800...1100),
            MascotPerch(y: 420, span: 820...1020),
            MascotPerch(y: 450, span: 1150...1512),
            MascotPerch(y: 500, span: 1200...1400),
        ])
    }

    func testWindowJustAboveTheEdgeLeavesNoRoom() {
        // Ends 10 points above the edge: no room for him there.
        let result = perches([window(100, 100, 400, 190), window(50, 300, 600, 300)])
        // (50...100 is too narrow to stand on.)
        XCTAssertEqual(result, [MascotPerch(y: 100, span: 100...500), MascotPerch(y: 300, span: 500...650)])
        // Ends well above: the edge is free.
        let free = perches([window(100, 100, 400, 150), window(50, 300, 600, 300)])
        XCTAssertEqual(free.last, MascotPerch(y: 300, span: 50...650))
    }

    func testFullyCoveredAndNarrowPiecesAreDropped() {
        let result = perches([
            window(0, 100, 1512, 800),       // covers everything below
            window(100, 300, 400, 300),
            window(560, 300, 200, 300),
        ])
        XCTAssertEqual(result, [MascotPerch(y: 100, span: 0...1512)])
        let narrow = perches([window(140, 250, 330, 400), window(100, 300, 400, 300)])
        // 100...140 and 470...500 are too narrow to stand on.
        XCTAssertEqual(narrow, [MascotPerch(y: 250, span: 140...470)])
    }

    func testOverlaysDoNotHideEdges() {
        let result = perches([
            window(0, 0, 1512, 982, pid: 7, owner: "Overlay", layer: 25), // a see-through overlay of another app
            window(0, 0, 1512, 982, pid: 99, layer: 26),                   // ours
            window(300, 280, 50, 50, owner: "Window Server", layer: 30),
            window(100, 300, 400, 300),
        ])
        XCTAssertEqual(result, [MascotPerch(y: 300, span: 100...500)])
        // A small floating panel in front does hide it.
        let panel = perches([window(200, 290, 100, 100, layer: 3), window(100, 300, 400, 300)])
        XCTAssertEqual(panel, [MascotPerch(y: 300, span: 100...200), MascotPerch(y: 300, span: 300...500)])
    }

    func testOtherScreen() {
        let second = CGRect(x: 1512, y: -200, width: 1920, height: 1080)
        let result = ScreenContextClassifier.perches(screen: second, windows: [window(1612, 300, 800, 300)],
                                                     menuBarHeight: 25, ownPID: 99)
        XCTAssertEqual(result, [MascotPerch(y: 500, span: 100...900)])
    }
}

final class GameDetectorTests: XCTestCase {
    func testCategories() {
        XCTAssertTrue(GameDetector.isGameCategory("public.app-category.games"))
        XCTAssertTrue(GameDetector.isGameCategory("public.app-category.action-games"))
        XCTAssertTrue(GameDetector.isGameCategory("public.app-category.role-playing-games"))
        XCTAssertTrue(GameDetector.isGameCategory("Public.App-Category.Puzzle-Games"))
        XCTAssertFalse(GameDetector.isGameCategory("public.app-category.developer-tools"))
        XCTAssertFalse(GameDetector.isGameCategory("public.app-category.entertainment"))
        XCTAssertFalse(GameDetector.isGameCategory(nil))
    }

    func testLaunchersAndSteamGames() {
        XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: "com.valvesoftware.steam", bundlePath: nil))
        XCTAssertTrue(GameDetector.isGame(
            category: nil, bundleID: "com.example.game",
            bundlePath: "/Users/me/Library/Application Support/Steam/steamapps/common/Game/Game.app"))
        XCTAssertTrue(GameDetector.isGame(category: "public.app-category.games", bundleID: nil, bundlePath: nil))
        XCTAssertFalse(GameDetector.isGame(category: "public.app-category.productivity",
                                           bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app"))
    }
}

final class MascotGazeTests: XCTestCase {
    let eye = MascotPoint(x: 100, y: 100)

    func testEightDirections() {
        func gaze(_ x: Double, _ y: Double) -> MascotGaze { .toward(MascotPoint(x: x, y: y), from: eye) }
        XCTAssertEqual(gaze(400, 100), MascotGaze(dx: 1, dy: 0))
        XCTAssertEqual(gaze(0, 100), MascotGaze(dx: -1, dy: 0))
        XCTAssertEqual(gaze(100, 500), MascotGaze(dx: 0, dy: 1))
        XCTAssertEqual(gaze(100, 0), MascotGaze(dx: 0, dy: -1))
        XCTAssertEqual(gaze(300, 300), MascotGaze(dx: 1, dy: 1))
        XCTAssertEqual(gaze(0, 0), MascotGaze(dx: -1, dy: -1))
        XCTAssertEqual(gaze(400, 150), MascotGaze(dx: 1, dy: 0), "shallow angle: level")
        XCTAssertEqual(gaze(104, 103), MascotGaze(dx: 0, dy: 0), "right on him: straight ahead")
    }

    func testWhichPosesFollowThePointer() {
        XCTAssertTrue(MascotGaze.follows(.stand))
        XCTAssertTrue(MascotGaze.follows(.watch))
        XCTAssertFalse(MascotGaze.follows(.walk))
        XCTAssertFalse(MascotGaze.follows(.type))
        XCTAssertFalse(MascotGaze.follows(.sleep))
    }
}

final class MascotTravelTests: XCTestCase {
    func testHopStartsAndEndsOnItsEdgesAndArcsOverThem() {
        let hop = MascotTravel(from: MascotPoint(x: 100, y: 37), to: MascotPoint(x: 400, y: 500),
                               start: .edge, end: .perch(500), apex: 10)
        XCTAssertEqual(hop.position(at: 0), MascotPoint(x: 100, y: 37))
        XCTAssertEqual(hop.position(at: 1), MascotPoint(x: 400, y: 500))
        var highest = Double.infinity
        var last = hop.position(at: 0)
        for i in 1...100 {
            let p = hop.position(at: Double(i) / 100)
            highest = min(highest, p.y)
            XCTAssertGreaterThan(p.x, last.x)
            last = p
        }
        XCTAssertEqual(highest, 10, accuracy: 1)
    }

    func testSwingDipsBelowTheAnchor() {
        let swing = MascotTravel(from: MascotPoint(x: 100, y: 61), to: MascotPoint(x: 400, y: 61),
                                 start: .board, end: .board, anchor: MascotPoint(x: 250, y: 37))
        XCTAssertEqual(swing.position(at: 0).x, 100, accuracy: 0.001)
        XCTAssertEqual(swing.position(at: 0).y, 61, accuracy: 0.001)
        XCTAssertEqual(swing.position(at: 1).x, 400, accuracy: 0.001)
        XCTAssertEqual(swing.position(at: 1).y, 61, accuracy: 0.001)
        let bottom = swing.position(at: 0.5)
        XCTAssertEqual(bottom.x, 250, accuracy: 0.001)
        XCTAssertGreaterThan(bottom.y, 150, "swings well down on the web")
        for i in 0...50 {
            let p = swing.position(at: Double(i) / 50)
            XCTAssertTrue((100...400).contains(p.x))
            XCTAssertGreaterThanOrEqual(p.y, 37)
        }
    }
}

final class MascotRound3Tests: XCTestCase {
    let notch = 660.0...852.0

    func world(_ context: ScreenContext, _ activity: Activity, attention: MascotAttention = .none,
               ground: [ClosedRange<Double>]? = nil, perches: [MascotPerch] = [],
               cursor: MascotPoint? = nil, gaming: Bool = false) -> MascotWorld {
        MascotWorld(width: 1512, notch: notch, context: context, activity: activity, attention: attention,
                    ground: ground, perches: perches, cursor: cursor, gaming: gaming)
    }

    func testFallsAsleepOnBoardThenHopsOntoWindowBelow() {
        var brain = MascotBrain(x: 300)
        run(&brain, world(.desktop, .thinking), seconds: 10)
        run(&brain, world(.desktop, .sleeping), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .hoverSleep)
        let below = world(.windowed, .sleeping, ground: [], perches: [MascotPerch(y: 300, span: 600...1300)])
        run(&brain, below, seconds: 4)
        XCTAssertEqual(brain.state.pose, .sleep)
        XCTAssertEqual(brain.state.perch, 300)
    }

    func run(_ brain: inout MascotBrain, _ world: MascotWorld, seconds: Double, seed: UInt64 = 1,
             each: (MascotBrain) -> Void = { _ in }) {
        var rng = SeededRandom(seed: seed)
        for _ in 0..<Int(seconds * 30) {
            brain.step(dt: 1.0 / 30, world: world, rng: &rng)
            each(brain)
        }
    }

    /// Puts him on a window top (after a first frame, which always counts as a context change).
    func perched(x: Double, y: Double, pose: MascotPose, _ w: MascotWorld) -> MascotBrain {
        var brain = MascotBrain(x: x)
        run(&brain, w, seconds: 1.0 / 30)
        brain.state.x = x
        brain.state.perch = y
        brain.state.feetY = y
        brain.state.pose = pose
        brain.state.elapsed = 0
        brain.state.duration = 100
        brain.state.targetX = nil
        brain.state.arrive = nil
        brain.state.toSpot = false
        brain.state.next = nil
        return brain
    }

    let scattered = [MascotPerch(y: 300, span: 100...500), MascotPerch(y: 420, span: 600...1000),
                     MascotPerch(y: 250, span: 1050...1450)]

    /// Where his feet are drawn: on a window top, hopping, or nil for the usual heights.
    func checkFeet(_ b: MascotBrain, _ w: MascotWorld, file: StaticString = #filePath, line: UInt = #line) {
        let s = b.state
        if let y = s.perch {
            XCTAssertTrue(s.pose.isOnEdge || s.pose.isBoarding, "\(s.pose) on a perch", file: file, line: line)
            if s.pose.isOnEdge {
                XCTAssertNotNil(b.perch(at: s.x, y: y, world: w), "\(s.pose) on thin air at \(s.x),\(y)", file: file, line: line)
                XCTAssertEqual(s.feetY, y, file: file, line: line)
            }
        }
        if s.pose.isTraveling {
            XCTAssertNotNil(s.travel, file: file, line: line)
            XCTAssertNotNil(s.feetY, file: file, line: line)
        } else {
            XCTAssertNil(s.travel, file: file, line: line)
        }
        if s.perch == nil && !s.pose.isTraveling { XCTAssertNil(s.feetY, "\(s.pose)", file: file, line: line) }
    }

    func testHopsAroundOnWindowTops() {
        let w = world(.windowed, .idle, ground: [], perches: scattered)
        var brain = MascotBrain(x: 300)
        var perchesVisited = Set<Double>()
        var hops = 0, peers = 0, naps = 0
        var last = brain.state
        run(&brain, w, seconds: 900, seed: 11) { b in
            checkFeet(b, w)
            if b.state.pose == .hop && last.pose != .hop { hops += 1 }
            if b.state.pose == .peer && last.pose != .peer { peers += 1 }
            if b.state.pose == .sleep && last.pose != .sleep { naps += 1 }
            if let y = b.state.perch { perchesVisited.insert(y) }
            // No teleporting: feet move a bounded amount per frame.
            XCTAssertLessThanOrEqual(abs(b.state.x - last.x), 45, "\(last.pose) -> \(b.state.pose)")
            if let y0 = last.feetY, let y1 = b.state.feetY {
                XCTAssertLessThanOrEqual(abs(y1 - y0), 60, "\(last.pose) -> \(b.state.pose)")
            }
            XCTAssertGreaterThanOrEqual(b.state.x, b.margin + b.halfWidth - 0.001)
            XCTAssertLessThanOrEqual(b.state.x, 1512 - b.margin - b.halfWidth + 0.001)
            last = b.state
        }
        XCTAssertGreaterThan(hops, 10)
        XCTAssertGreaterThan(peers, 3)
        XCTAssertGreaterThan(naps, 0)
        XCTAssertEqual(perchesVisited, [250, 300, 420])
    }

    func testHopsBetweenTheMenuBarEdgeAndWindowTops() {
        let w = world(.windowed, .idle, ground: [0...640, 870...1512], perches: scattered)
        var brain = MascotBrain(x: 300)
        var onEdge = 0, onPerch = 0
        run(&brain, w, seconds: 900, seed: 4) { b in
            checkFeet(b, w)
            guard b.state.pose.isOnEdge else { return }
            if b.state.perch == nil {
                onEdge += 1
                XCTAssertTrue(b.onGround(b.state.x, world: w))
            } else {
                onPerch += 1
            }
        }
        XCTAssertGreaterThan(onEdge, 30 * 60)
        XCTAssertGreaterThan(onPerch, 30 * 60)
    }

    func testGoesToTheSpotFromAWindowTopToWork() {
        // The spot has a window under the menu bar: he hops straight up to it.
        let ground: [ClosedRange<Double>] = [0...640, 870...1512]
        var brain = perched(x: 300, y: 300, pose: .peer, world(.windowed, .idle, ground: ground, perches: scattered))
        run(&brain, world(.windowed, .idle, ground: ground, perches: scattered), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .peer)
        let busy = world(.windowed, .thinking, ground: ground, perches: scattered)
        run(&brain, busy, seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .hop)
        run(&brain, busy, seconds: 6) { b in self.checkFeet(b, busy) }
        XCTAssertEqual(brain.state.pose, .type)
        XCTAssertNil(brain.state.perch)
        XCTAssertNil(brain.state.feetY)
        XCTAssertEqual(brain.state.x, brain.spot(in: busy), accuracy: 0.001)

        // No window under the spot: the board picks him up and he types in the air.
        var flyer = perched(x: 300, y: 300, pose: .sit, world(.windowed, .idle, ground: [], perches: scattered))
        let bare = world(.windowed, .thinking, ground: [], perches: scattered)
        run(&flyer, bare, seconds: 0.1)
        XCTAssertEqual(flyer.state.pose, .boardUp)
        XCTAssertGreaterThan(flyer.state.duration, flyer.boardDuration, "a longer way up")
        var lastY = flyer.state.feetY ?? 300
        run(&flyer, bare, seconds: 8) { b in
            self.checkFeet(b, bare)
            if let y = b.state.feetY {
                XCTAssertLessThanOrEqual(y, lastY + 0.001, "only goes up")
                lastY = y
            }
        }
        XCTAssertEqual(flyer.state.pose, .hoverType)
        XCTAssertNil(flyer.state.perch)
        XCTAssertEqual(flyer.state.x, flyer.spot(in: bare), accuracy: 10)
    }

    func testRidesAMovingWindowAndIsPickedUpWhenItCloses() {
        var brain = perched(x: 300, y: 300, pose: .sit, world(.windowed, .idle, ground: [], perches: scattered))
        run(&brain, world(.windowed, .sleeping, ground: [], perches: scattered), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .sleep)
        // Dragged down a bit: he rides along.
        let moved = [MascotPerch(y: 330, span: 120...520)]
        run(&brain, world(.windowed, .sleeping, ground: [], perches: moved), seconds: 0.1)
        XCTAssertEqual(brain.state.perch, 330)
        XCTAssertEqual(brain.state.feetY, 330)
        XCTAssertEqual(brain.state.pose, .sleep)
        // Closed: onto the board, still asleep.
        run(&brain, world(.windowed, .sleeping, ground: []), seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardUp)
        run(&brain, world(.windowed, .sleeping, ground: []), seconds: 3)
        XCTAssertEqual(brain.state.pose, .hoverSleep)
        XCTAssertNil(brain.state.perch)
        XCTAssertNil(brain.state.feetY)
    }

    func testContextChangeDropsWindowTops() {
        var brain = perched(x: 300, y: 300, pose: .peer, world(.windowed, .idle, ground: [], perches: scattered))
        run(&brain, world(.windowed, .idle, ground: [], perches: scattered), seconds: 0.1)
        XCTAssertEqual(brain.state.perch, 300)
        run(&brain, world(.fullscreen, .idle), seconds: 0.1)
        XCTAssertNil(brain.state.perch)
        XCTAssertNil(brain.state.feetY)
        XCTAssertTrue(brain.state.pose.isOnEdge)
    }

    func testWebSwingsAreRareAndShort() {
        for context in [ScreenContext.desktop, .windowed] {
            let w = world(context, .idle, ground: context == .desktop ? nil : [0...640, 870...1512],
                          perches: context == .desktop ? [] : scattered)
            var brain = MascotBrain(x: 400)
            var swings = 0
            var swingTime = 0.0
            var last = brain.state.pose
            run(&brain, w, seconds: 1800, seed: 21) { b in
                if b.state.pose == .swing {
                    swingTime += 1.0 / 30
                    XCTAssertLessThanOrEqual(b.state.duration, 3, "a few seconds at most")
                    XCTAssertNotNil(b.state.travel?.anchor)
                    XCTAssertEqual(b.state.thread, 0)
                    if last != .swing { swings += 1 }
                }
                last = b.state.pose
            }
            XCTAssertGreaterThan(swings, 0, "\(context)")
            XCTAssertLessThanOrEqual(swings, Int(1800 / brain.swingCooldown) + 1, "\(context)")
            XCTAssertLessThan(swingTime, 1800 * 0.03, "\(context): swinging only now and then")
        }
    }

    func testNoSwingsInFullscreen() {
        var brain = MascotBrain(x: 400)
        brain.state.sinceSwing = 1000
        run(&brain, world(.fullscreen, .idle), seconds: 600, seed: 5) { b in
            XCTAssertNotEqual(b.state.pose, .swing)
            XCTAssertNotEqual(b.state.pose, .hop)
        }
    }

    // MARK: Gaming

    func testWearsAHeadsetAndWatchesWhileGaming() {
        var brain = MascotBrain(x: 300)
        let game = world(.fullscreen, .sleeping, cursor: MascotPoint(x: 900, y: 500), gaming: true)
        run(&brain, game, seconds: 1)
        XCTAssertTrue(brain.state.headset)
        XCTAssertEqual(brain.state.pose, .watch, "gaming keeps him awake")
        XCTAssertEqual(brain.state.facing, 1, "faces the pointer")
        let x = brain.state.x
        run(&brain, world(.fullscreen, .idle, cursor: MascotPoint(x: 100, y: 500), gaming: true), seconds: 30)
        XCTAssertEqual(brain.state.pose, .watch)
        XCTAssertEqual(brain.state.x, x, "stays put instead of wandering")
        XCTAssertEqual(brain.state.facing, -1)

        // Work still wins.
        run(&brain, world(.fullscreen, .thinking, gaming: true), seconds: 10)
        XCTAssertEqual(brain.state.pose, .type)
        XCTAssertTrue(brain.state.headset)

        // On the desktop: watches from the board.
        run(&brain, world(.desktop, .idle, gaming: true), seconds: 5)
        XCTAssertEqual(brain.state.pose, .hoverWatch)

        // Done gaming: headset off, back to normal.
        run(&brain, world(.desktop, .sleeping), seconds: 0.1)
        XCTAssertFalse(brain.state.headset)
        XCTAssertEqual(brain.state.pose, .hoverSleep)
    }

    func testGamingWhileHangingOrHopping() {
        var brain = MascotBrain(x: 756)
        brain.state.pose = .hang
        brain.state.thread = 44
        run(&brain, world(.desktop, .idle), seconds: 0.1)
        run(&brain, world(.desktop, .idle, gaming: true), seconds: 3)
        XCTAssertEqual(brain.state.pose, .hoverWatch)
        XCTAssertEqual(brain.state.thread, 0)

        let w = world(.windowed, .idle, ground: [], perches: scattered)
        var hopper = perched(x: 300, y: 300, pose: .peer, w)
        // Hurry his decisions along until he hops.
        var rng = SeededRandom(seed: 3)
        for _ in 0..<2000 where hopper.state.pose != .hop {
            if hopper.state.duration.isFinite { hopper.state.elapsed = hopper.state.duration }
            hopper.step(dt: 1.0 / 30, world: w, rng: &rng)
        }
        XCTAssertEqual(hopper.state.pose, .hop)
        run(&hopper, world(.windowed, .idle, ground: [], perches: scattered, gaming: true), seconds: 3)
        XCTAssertEqual(hopper.state.pose, .watch)
        XCTAssertNotNil(hopper.state.perch)
    }

    // MARK: Anything goes

    func testSurvivesRandomWorldsWithWindowTops() {
        var rng = SeededRandom(seed: 77)
        var brain = MascotBrain(x: 500)
        brain.swingCooldown = 20
        let perchSets: [[MascotPerch]] = [[], scattered, [MascotPerch(y: 600, span: 0...1512)],
                                          [MascotPerch(y: 200, span: 300...420), MascotPerch(y: 700, span: 900...1300)]]
        let grounds: [[ClosedRange<Double>]] = [[0...1512], [], [100...500], [0...600, 1000...1512]]
        for round in 0..<200 {
            func pick<T>(_ items: [T]) -> T { items[Int(rng.nextUnit() * Double(items.count)) % items.count] }
            let context = pick([ScreenContext.desktop, .windowed, .windowed, .fullscreen])
            let activity = pick([Activity.thinking, .waiting, .idle, .idle, .sleeping])
            let attention = pick([MascotAttention.none, .none, .chat(typing: false)])
            let gaming = rng.nextUnit() < 0.2
            let w = world(context, activity, attention: attention,
                          ground: context == .windowed ? pick(grounds) : nil,
                          perches: context == .windowed ? pick(perchSets) : [],
                          cursor: MascotPoint(x: rng.nextUnit() * 1512, y: rng.nextUnit() * 982), gaming: gaming)
            let seconds = round % 3 == 0 ? 15.0 : rng.nextUnit() * 4
            var stuck = 0
            run(&brain, w, seconds: seconds, seed: UInt64(round)) { b in
                XCTAssertTrue(b.state.x.isFinite)
                XCTAssertGreaterThanOrEqual(b.state.x, b.margin + b.halfWidth - 0.001)
                XCTAssertLessThanOrEqual(b.state.x, 1512 - b.margin - b.halfWidth + 0.001)
                XCTAssertEqual(b.state.headset, gaming)
                if b.state.travel == nil && b.state.pose.isTraveling { XCTFail("traveling without a plan") }
                if b.state.perch != nil && !b.state.pose.isBoarding && b.perch(at: b.state.x, y: b.state.perch!, world: w) == nil {
                    stuck += 1
                    XCTAssertLessThanOrEqual(stuck, 1, "\(b.state.pose) on a perch that is gone in \(w)")
                } else {
                    stuck = 0
                }
                if context != .windowed { XCTAssertNil(b.state.perch) }
            }
            if seconds >= 15, activity == .thinking || activity == .waiting || attention.isChat {
                XCTAssertEqual(brain.state.x, brain.spot(in: w), accuracy: brain.spotTolerance, "\(w)")
                XCTAssertNil(brain.state.perch)
                let expected: MascotPose = activity == .thinking ? .type : activity == .waiting ? .wave : .watch
                XCTAssertEqual(brain.state.pose.grounded, expected, "\(w)")
            } else if seconds >= 15, gaming {
                XCTAssertEqual(brain.state.pose.grounded, .watch, "\(w)")
            }
        }
    }
}
