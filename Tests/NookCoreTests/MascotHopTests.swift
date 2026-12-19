import XCTest
@testable import NookCore

/// Window tops and hops between them: the cases that looked buggy on screen.
final class MascotHopTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let notch = 660.0...852.0
    let ownPID: Int32 = 99

    func window(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, pid: Int32 = 5,
                owner: String? = "App", layer: Int = 0) -> WindowSnapshot {
        WindowSnapshot(bounds: CGRect(x: x, y: y, width: w, height: h), layer: layer, ownerPID: pid, ownerName: owner)
    }

    func perches(_ windows: [WindowSnapshot]) -> [MascotPerch] {
        ScreenContextClassifier.perches(screen: screen, windows: windows, menuBarHeight: 37, ownPID: ownPID)
    }

    func world(_ perches: [MascotPerch], ground: [ClosedRange<Double>] = [],
               activity: Activity = .idle) -> MascotWorld {
        MascotWorld(width: 1512, notch: notch, context: .windowed, activity: activity, ground: ground, perches: perches)
    }

    func run(_ brain: inout MascotBrain, _ world: MascotWorld, seconds: Double, seed: UInt64 = 1,
             each: (MascotBrain) -> Void = { _ in }) {
        var rng = SeededRandom(seed: seed)
        for _ in 0..<Int(seconds * 30) {
            brain.step(dt: 1.0 / 30, world: world, rng: &rng)
            each(brain)
        }
    }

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

    /// Hurries his decisions along until he hops onto the window top at `y`.
    func hopping(to y: Double, from brain: MascotBrain, _ w: MascotWorld, seed: UInt64) -> MascotBrain? {
        var brain = brain
        var rng = SeededRandom(seed: seed)
        for _ in 0..<5000 {
            if brain.state.pose == .hop, brain.state.travel?.end == .perch(y) { return brain }
            if brain.state.duration.isFinite && !brain.state.pose.isTraveling { brain.state.elapsed = brain.state.duration }
            brain.step(dt: 1.0 / 30, world: w, rng: &rng)
        }
        return nil
    }

    /// No teleporting, and never standing on a window top that is not there.
    func checkSmooth(_ b: MascotBrain, after last: MascotState, _ w: MascotWorld,
                     file: StaticString = #filePath, line: UInt = #line) {
        if let y0 = last.feetY, let y1 = b.state.feetY {
            XCTAssertLessThanOrEqual(abs(y1 - y0), 60, "\(last.pose) -> \(b.state.pose)", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(abs(b.state.x - last.x), 45, file: file, line: line)
        if let y = b.state.perch, b.state.pose.isOnEdge {
            XCTAssertNotNil(b.perch(at: b.state.x, y: y, world: w), "\(b.state.pose) on thin air", file: file, line: line)
        }
    }

    // MARK: Which edges count

    func testOwnSettingsWindowHidesTheEdgesBehindIt() {
        // As on screen: our Settings window in front, System Settings mostly behind it, a big window at the back.
        let windows = [
            window(0, 0, 1512, 982, pid: ownPID, layer: 26),           // little Claude's panel
            window(560, 0, 400, 300, pid: ownPID, layer: 27),          // the notch panel
            window(300, 52, 700, 640, pid: ownPID, owner: "ClaudeNook"), // our Settings window
            window(420, 112, 620, 560, pid: 6, owner: "System Settings"),
            window(60, 37, 1400, 860, pid: 7, owner: "GDLauncher"),
        ]
        // System Settings shows 1000...1040 of its top: too little to stand on. Nothing in the middle of Settings.
        XCTAssertEqual(perches(windows), [])

        // Settings lower down: its own top is a window top like any other, and it still hides the one behind.
        let lower = [
            window(0, 0, 1512, 982, pid: ownPID, layer: 26),
            window(300, 200, 700, 500, pid: ownPID, owner: "ClaudeNook"),
            window(200, 300, 1000, 400, pid: 6, owner: "System Settings"),
        ]
        XCTAssertEqual(perches(lower), [MascotPerch(y: 200, span: 300...1000),
                                        MascotPerch(y: 300, span: 200...300),
                                        MascotPerch(y: 300, span: 1000...1200)])
    }

    func testOurOwnOverlayPanelsStillHideNothing() {
        // The notch panel (with the chat open) reaches down over a window top: it is see-through around the chat.
        let result = perches([window(500, 0, 500, 500, pid: ownPID, layer: 27), window(100, 300, 1000, 300)])
        XCTAssertEqual(result, [MascotPerch(y: 300, span: 100...1100)])
    }

    // MARK: Covered while he stands on it

    func testOwnSettingsBroughtToFrontOverHisWindowTop() {
        let back = window(100, 300, 600, 300, pid: 6)
        let before = world(perches([back]))
        var brain = perched(x: 400, y: 300, pose: .sit, before)
        run(&brain, before, seconds: 0.1)
        XCTAssertEqual(brain.state.perch, 300)

        // Settings opens in front of him, its top well above his window top.
        let after = world(perches([window(300, 150, 300, 400, pid: ownPID, owner: "ClaudeNook"), back]))
        XCTAssertNil(brain.perch(at: 400, y: 300, world: after), "the edge under him is hidden")
        run(&brain, after, seconds: 0.1)
        XCTAssertEqual(brain.state.pose, .boardUp, "the board picks him up")
        var last = brain.state
        run(&brain, after, seconds: 3) { b in
            self.checkSmooth(b, after: last, after)
            last = b.state
        }
    }

    // MARK: Mid-hop

    func testTargetVanishesMidHop() {
        let home = MascotPerch(y: 300, span: 100...500), target = MascotPerch(y: 420, span: 600...1000)
        let both = world([home, target])
        guard var brain = hopping(to: 420, from: perched(x: 300, y: 300, pose: .walk, both), both, seed: 3) else {
            return XCTFail("never hopped")
        }
        run(&brain, both, seconds: 0.2)
        XCTAssertEqual(brain.state.pose, .hop)

        // The window he is jumping to closes.
        let gone = world([home])
        var last = brain.state
        var landedOnNothing = false
        run(&brain, gone, seconds: 3) { b in
            self.checkSmooth(b, after: last, gone)
            if b.state.perch == 420 { landedOnNothing = true }
            last = b.state
        }
        XCTAssertFalse(landedOnNothing)
        XCTAssertNil(brain.state.perch)
        XCTAssertTrue(brain.state.pose.isHover, "\(brain.state.pose): caught by the board")
    }

    func testTargetMovesOrIsReplacedMidHop() {
        let home = MascotPerch(y: 300, span: 100...500), target = MascotPerch(y: 420, span: 600...1000)
        let both = world([home, target])
        guard let start = hopping(to: 420, from: perched(x: 300, y: 300, pose: .walk, both), both, seed: 3) else {
            return XCTFail("never hopped")
        }

        // Dragged down a little: he lands on it where it is now.
        var brain = start
        let moved = world([home, MascotPerch(y: 436, span: 600...1000)])
        var last = brain.state
        run(&brain, moved, seconds: 1.2) { b in
            self.checkSmooth(b, after: last, moved)
            last = b.state
        }
        XCTAssertEqual(brain.state.perch, 436)
        XCTAssertEqual(brain.state.feetY, 436)

        // Closed, with another window lower down there: he carries on down onto that one.
        brain = start
        let lower = world([home, MascotPerch(y: 700, span: 400...1200)])
        last = brain.state
        run(&brain, lower, seconds: 1.5) { b in
            self.checkSmooth(b, after: last, lower)
            last = b.state
        }
        XCTAssertEqual(brain.state.perch, 700)
    }

    func testMenuBarEdgeVanishesMidHop() {
        let ground: [ClosedRange<Double>] = [0...640]
        let home = MascotPerch(y: 300, span: 100...500)
        let w = world([home], ground: ground)
        var brain = perched(x: 300, y: 300, pose: .walk, w)
        var rng = SeededRandom(seed: 9)
        for _ in 0..<5000 where !(brain.state.pose == .hop && brain.state.travel?.end == .edge) {
            if brain.state.duration.isFinite && !brain.state.pose.isTraveling { brain.state.elapsed = brain.state.duration }
            brain.step(dt: 1.0 / 30, world: w, rng: &rng)
        }
        XCTAssertEqual(brain.state.travel?.end, .edge)
        // The window under the menu bar closes: no edge to land on there any more.
        let bare = world([home], ground: [])
        var last = brain.state
        run(&brain, bare, seconds: 4) { b in
            self.checkSmooth(b, after: last, bare)
            if b.state.pose.isOnEdge && b.state.perch == nil { XCTFail("standing on a menu bar edge that is gone") }
            last = b.state
        }
    }

    // MARK: The notch

    func testHopsNeverPassBehindTheNotch() {
        let scattered = [MascotPerch(y: 300, span: 100...500), MascotPerch(y: 420, span: 600...1000),
                         MascotPerch(y: 250, span: 1050...1450)]
        let w = world(scattered, ground: [0...640, 870...1512])
        var brain = MascotBrain(x: 300)
        var crossings = 0
        run(&brain, w, seconds: 1200, seed: 4) { b in
            guard b.state.pose.isTraveling, let feet = b.state.feetY else { return }
            let underNotch = b.state.x + b.halfWidth > self.notch.lowerBound && b.state.x - b.halfWidth < self.notch.upperBound
            if underNotch {
                crossings += 1
                XCTAssertGreaterThanOrEqual(feet, w.hoverY - 0.001, "behind the notch mid-\(b.state.pose)")
            }
        }
        XCTAssertGreaterThan(crossings, 0, "hops under the notch between windows still happen")
    }
}
