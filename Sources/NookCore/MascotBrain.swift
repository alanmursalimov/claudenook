import Foundation

public enum MascotPose: String, Sendable, CaseIterable {
    // Standing on an edge: the bottom of the menu bar over a window, or the border of the black strip.
    case walk, run, stand, lookAround, jump, wave, sit, type, sleep, watch
    // In the air, on the hoverboard.
    case hoverCruise, hoverType, hoverWave, hoverSleep, hoverWatch
    // Getting on and off the hoverboard.
    case boardUp, boardDown
    // Desktop: hanging from the notch like a spider.
    case hangDrop, hang, hangSleep, hangClimb
    /// Crouched at the edge, reading what is in the window below.
    case peer
    /// Hopping between window tops, or swinging on a web from the menu bar edge.
    case hop, swing

    public var isHanging: Bool {
        switch self {
        case .hangDrop, .hang, .hangSleep, .hangClimb: return true
        default: return false
        }
    }

    public var isHover: Bool {
        switch self {
        case .hoverCruise, .hoverType, .hoverWave, .hoverSleep, .hoverWatch: return true
        default: return false
        }
    }

    public var isBoarding: Bool {
        self == .boardUp || self == .boardDown
    }

    /// In the air between two places (see `MascotTravel`).
    public var isTraveling: Bool {
        self == .hop || self == .swing
    }

    /// Standing on an edge (not flying, hanging, hopping or getting on or off the board).
    public var isOnEdge: Bool {
        !isHanging && !isHover && !isBoarding && !isTraveling
    }

    public var isAsleep: Bool {
        self == .sleep || self == .hoverSleep || self == .hangSleep
    }

    /// The same thing done on the hoverboard.
    public var airborne: MascotPose {
        switch self {
        case .type: return .hoverType
        case .wave: return .hoverWave
        case .sleep: return .hoverSleep
        case .watch: return .hoverWatch
        case .walk, .run, .stand, .lookAround, .jump, .sit: return .hoverCruise
        default: return self
        }
    }

    /// The same thing done standing on an edge.
    public var grounded: MascotPose {
        switch self {
        case .hoverType: return .type
        case .hoverWave: return .wave
        case .hoverSleep: return .sleep
        case .hoverWatch: return .watch
        case .hoverCruise: return .walk
        default: return self
        }
    }

    /// How far up from the edge to the hoverboard he is: 0 on the edge, 1 on the board
    /// (getting on or off slides between the two, so nothing jumps).
    public func airLift(progress: Double) -> Double {
        func ease(_ v: Double) -> Double {
            let c = min(1, max(0, v))
            return c * c * (3 - 2 * c)
        }
        switch self {
        case .boardUp: return progress < 0.55 ? 0 : ease((progress - 0.55) / 0.45)
        case .boardDown: return progress < 0.45 ? 1 - ease(progress / 0.45) : 0
        default: return isHover ? 1 : 0
        }
    }
}

/// A point on screen, in points from the top-left corner.
public struct MascotPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// The top edge of a window lower down the screen, with room above it to stand.
public struct MascotPerch: Equatable, Sendable {
    /// The edge's distance from the top of the screen, in points.
    public var y: Double
    /// Its visible stretch, in points from the screen's left edge.
    public var span: ClosedRange<Double>

    public init(y: Double, span: ClosedRange<Double>) {
        self.y = y
        self.span = span
    }
}

/// What he stands on.
public enum MascotFooting: Equatable, Sendable {
    /// The main edge: the bottom of the menu bar (over a window) or of the black strip.
    case edge
    /// A window top lower down, at this distance from the top of the screen.
    case perch(Double)
    /// The hoverboard.
    case board
}

/// A hop or a web swing from one place to another.
public struct MascotTravel: Equatable, Sendable {
    public var from: MascotPoint
    public var to: MascotPoint
    public var start: MascotFooting
    public var end: MascotFooting
    /// Where the web is attached (swings only).
    public var anchor: MascotPoint?
    /// Highest point of a hop (the smallest y).
    public var apex: Double
    /// What to do after landing; nil carries on wandering.
    public var then: MascotPose?

    public init(from: MascotPoint, to: MascotPoint, start: MascotFooting, end: MascotFooting,
                anchor: MascotPoint? = nil, apex: Double = 0, then: MascotPose? = nil) {
        self.from = from
        self.to = to
        self.start = start
        self.end = end
        self.anchor = anchor
        self.apex = apex
        self.then = then
    }

    /// Where his feet are at `progress` (0...1).
    /// Hops fly like a thrown ball through `apex`; swings swing like a pendulum around `anchor`.
    public func position(at progress: Double) -> MascotPoint {
        let s = min(1, max(0, progress))
        if let anchor {
            // Slow at both ends, fastest at the bottom.
            let e = (1 - cos(Double.pi * s)) / 2
            let a0 = atan2(from.x - anchor.x, from.y - anchor.y)
            let a1 = atan2(to.x - anchor.x, to.y - anchor.y)
            let r0 = ((from.x - anchor.x) * (from.x - anchor.x) + (from.y - anchor.y) * (from.y - anchor.y)).squareRoot()
            let r1 = ((to.x - anchor.x) * (to.x - anchor.x) + (to.y - anchor.y) * (to.y - anchor.y)).squareRoot()
            let angle = a0 + (a1 - a0) * e
            let r = r0 + (r1 - r0) * e
            let x = min(max(anchor.x + r * sin(angle), min(from.x, to.x)), max(from.x, to.x))
            return MascotPoint(x: x, y: anchor.y + r * cos(angle))
        }
        let x = from.x + (to.x - from.x) * s
        let rise = max(0, from.y - apex), fall = max(0, to.y - apex)
        let up = rise.squareRoot(), down = fall.squareRoot()
        // Rising and falling take time like under gravity: the longer drop takes longer.
        let peak = up + down > 0 ? up / (up + down) : 0.5
        let y: Double
        if s < peak {
            let u = (peak - s) / peak
            y = apex + rise * u * u
        } else if peak < 1 {
            let u = (s - peak) / (1 - peak)
            y = apex + fall * u * u
        } else {
            y = to.y
        }
        return MascotPoint(x: x, y: y)
    }
}

/// Which way his pupils look, one pixel off center at most.
public struct MascotGaze: Equatable, Sendable {
    /// -1 left, 0 ahead, +1 right (on screen, not relative to where he faces).
    public var dx: Int
    /// -1 up, 0 level, +1 down.
    public var dy: Int

    public init(dx: Int, dy: Int) {
        self.dx = dx
        self.dy = dy
    }

    /// Looking one pixel toward `target` in one of eight directions; straight ahead when it is right on him.
    public static func toward(_ target: MascotPoint, from eye: MascotPoint, deadZone: Double = 12) -> MascotGaze {
        let vx = target.x - eye.x, vy = target.y - eye.y
        let length = (vx * vx + vy * vy).squareRoot()
        guard length > deadZone, length.isFinite else { return MascotGaze(dx: 0, dy: 0) }
        // sin(22.5°): splits the circle into eight equal directions.
        let split = 0.382_683_43
        let cx = vx / length, cy = vy / length
        return MascotGaze(dx: abs(cx) > split ? (cx > 0 ? 1 : -1) : 0,
                          dy: abs(cy) > split ? (cy > 0 ? 1 : -1) : 0)
    }

    /// Poses calm enough for his eyes to follow the mouse pointer.
    public static func follows(_ pose: MascotPose) -> Bool {
        switch pose {
        case .stand, .sit, .watch, .hoverWatch, .wave, .hoverWave: return true
        default: return false
        }
    }
}

/// Something on screen little Claude should keep an eye on.
public enum MascotAttention: Equatable, Sendable {
    case none
    /// The chat in the notch is open; `typing` while you type in it.
    case chat(typing: Bool)

    public var isChat: Bool {
        if case .chat = self { return true }
        return false
    }

    public var isTyping: Bool { self == .chat(typing: true) }
}

public struct MascotWorld: Equatable, Sendable {
    /// Screen width in points.
    public var width: Double
    /// Horizontal extent of the notch (including anything drawn around it right now),
    /// nil when nothing covers the top of the screen.
    public var notch: ClosedRange<Double>?
    public var context: ScreenContext
    public var activity: Activity
    public var attention: MascotAttention
    /// Stretches of the top edge he can stand on, in points from the left edge:
    /// the whole width in fullscreen, the tops of windows right under the menu bar when windowed,
    /// nothing on the desktop. Everywhere else he rides the hoverboard.
    public var ground: [ClosedRange<Double>]
    /// Tops of windows lower down that he can hop onto (windowed only).
    public var perches: [MascotPerch]
    /// Feet on the main edge and on the hoverboard, in points from the top of the screen.
    public var edgeY: Double
    public var hoverY: Double
    /// The mouse pointer, in points from the screen's top-left corner.
    public var cursor: MascotPoint?
    /// You are playing a game: he puts his headset on and watches.
    public var gaming: Bool

    /// - Parameter ground: nil means the default for the context (everything, or nothing on the desktop).
    public init(width: Double, notch: ClosedRange<Double>?, context: ScreenContext, activity: Activity,
                attention: MascotAttention = .none, ground: [ClosedRange<Double>]? = nil,
                perches: [MascotPerch] = [], edgeY: Double = 37, hoverY: Double = 61,
                cursor: MascotPoint? = nil, gaming: Bool = false) {
        self.width = width
        self.notch = notch
        self.context = context
        self.activity = activity
        self.attention = attention
        self.ground = ground ?? (context == .desktop ? [] : [0...width])
        self.perches = perches
        self.edgeY = edgeY
        self.hoverY = hoverY
        self.cursor = cursor
        self.gaming = gaming
    }

    public var notchCenter: Double {
        notch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? width / 2
    }

    /// What he stays close to: the notch, or the middle of the screen without one.
    public var anchor: ClosedRange<Double> {
        notch ?? (width / 2)...(width / 2)
    }
}

public struct MascotState: Equatable, Sendable {
    /// Center x in points from the screen's left edge.
    public var x: Double
    /// +1 facing right, -1 facing left.
    public var facing: Int
    public var pose: MascotPose
    /// Seconds spent in the current pose.
    public var elapsed: Double = 0
    /// How long the current pose lasts (infinity = until something changes).
    public var duration: Double = .infinity
    /// Height of a jump, in points.
    public var lift: Double = 0
    /// Length of the spider thread below the notch, in points.
    public var thread: Double = 0
    /// Where he is running or flying to.
    public var targetX: Double?
    /// What to do on reaching `targetX` (the edge version of the pose; `hangDrop` for the spider act).
    public var arrive: MascotPose?
    /// `targetX` is the spot right of the notch (it follows the notch as it changes).
    public var toSpot = false
    /// Pose to take after climbing back up the thread or getting on or off the board.
    public var next: MascotPose?
    /// You are typing in the chat he is watching.
    public var typing = false
    /// The window top he stands on (its distance from the top of the screen); nil on the main edge or in the air.
    public var perch: Double?
    /// Where his feet are, in points from the top of the screen, while on a window top, hopping or swinging;
    /// nil leaves it to the usual edge or hoverboard height.
    public var feetY: Double?
    /// The hop or swing under way.
    public var travel: MascotTravel?
    /// Seconds since the last web swing (they are rare).
    public var sinceSwing = 0.0
    /// Wearing the gaming headset.
    public var headset = false

    public init(x: Double, facing: Int = 1, pose: MascotPose = .stand) {
        self.x = x
        self.facing = facing
        self.pose = pose
    }

    /// How far through the current pose he is, 0...1 (0 for poses without an end).
    public var progress: Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        return min(1, max(0, elapsed / duration))
    }
}

public protocol RandomSource {
    /// A value in 0..<1.
    mutating func nextUnit() -> Double
}

public struct SystemRandom: RandomSource {
    public init() {}
    public mutating func nextUnit() -> Double { Double.random(in: 0..<1) }
}

/// SplitMix64, for repeatable tests.
public struct SeededRandom: RandomSource {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func nextUnit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }
}

/// Decides what little Claude does, frame by frame. No drawing, no timers: call `step`.
public struct MascotBrain: Sendable {
    public var halfWidth = 16.0
    public var margin = 10.0
    public var walkSpeed = 32.0
    /// Running to a spot: about three times walking.
    public var runSpeed = 96.0
    public var hoverSpeed = 58.0
    /// Flying to a spot.
    public var hoverRushSpeed = 130.0
    public var threadSpeed = 36.0
    public var maxThread = 44.0
    /// How far past either side of the notch he wanders, in points.
    public var roam = 300.0
    /// Seconds to get on or off the hoverboard.
    public var boardDuration = 0.7
    /// Gap between the notch and the spot where he works and watches the chat.
    public var spotGap = 26.0
    /// How far from the spot counts as being there.
    public var spotTolerance = 14.0
    /// How far sideways he hops to another window top.
    public var hopReach = 450.0
    /// Pull on him while hopping, in points per second squared.
    public var gravity = 1500.0
    /// Seconds between web swings at the least (they are fun, but distracting all the time).
    public var swingCooldown = 90.0
    /// How far one swing takes him.
    public var swingDistance = 160.0...360.0

    public var state: MascotState
    private var lastContext: ScreenContext?
    private var lastDesire: Desire?

    /// What he wants to be doing, given the world.
    private enum Desire: Equatable, Sendable {
        case wander
        case sleep
        /// Go to the spot right of the notch and do this (edge version of the pose).
        case spot(MascotPose)
        /// You are gaming: headset on, stay put and watch.
        case game
    }

    public init(x: Double = 200) {
        state = MascotState(x: x)
    }

    public mutating func step(dt: Double, world: MascotWorld, rng: inout some RandomSource) {
        state.typing = world.attention.isTyping
        state.headset = world.gaming
        state.sinceSwing += dt
        let desire = desire(in: world)
        if world.context != lastContext || desire != lastDesire {
            let contextChanged = world.context != lastContext
            lastContext = world.context
            lastDesire = desire
            react(to: world, desire: desire, contextChanged: contextChanged, rng: &rng)
        }
        if state.toSpot, state.targetX != nil { state.targetX = spot(in: world) }

        keepVisible(world: world)
        keepAtSpot(world: world)
        settle(world: world)
        checkLanding(world: world)

        state.elapsed += dt
        let done = state.elapsed >= state.duration

        switch state.pose {
        case .walk:
            moveOnEdge(speed: walkSpeed, dt: dt, world: world, rng: &rng)
            if done && !state.pose.isTraveling { wanderOnEdge(world: world, rng: &rng) }

        case .run:
            guard let target = state.targetX else {
                enter(.walk, rng: &rng)
                break
            }
            let stepSize = runSpeed * dt
            let delta = target - state.x
            if abs(delta) <= stepSize && onGround(target, world: world) {
                state.x = target
                arrive(world: world, rng: &rng)
            } else if abs(delta) <= stepSize {
                boardUp(then: .hoverCruise)
            } else {
                state.facing = delta > 0 ? 1 : -1
                let next = state.x + Double(state.facing) * stepSize
                if onGround(next, world: world) {
                    state.x = next
                } else {
                    // The window he runs on ends here: hop on the board and fly the rest.
                    boardUp(then: .hoverCruise)
                }
            }

        case .jump:
            let t = min(1, state.elapsed / state.duration)
            state.lift = sin(Double.pi * t) * 14
            moveOnEdge(speed: walkSpeed * 1.4, dt: dt, world: world, rng: &rng)
            if done {
                state.lift = 0
                set(.walk, duration: random(2, 5, &rng))
            }

        case .stand, .lookAround, .wave, .sit, .peer:
            if done { wanderOnEdge(world: world, rng: &rng) }

        case .sleep:
            // A short nap while wandering ends; sleeping because nothing is going on does not.
            if done { wanderOnEdge(world: world, rng: &rng) }

        case .type, .watch, .hoverSleep, .hangSleep, .hoverWave, .hoverWatch:
            break

        case .hop, .swing:
            guard let travel = state.travel else {
                enter(.walk, rng: &rng)
                break
            }
            let point = travel.position(at: state.progress)
            let (low, high) = screenBounds(world)
            state.x = min(max(point.x, low), high)
            state.feetY = point.y
            if done { land(world: world, rng: &rng) }

        case .hoverType:
            // Drift a little while working.
            drift(by: sin(state.elapsed * 0.6) * 3 * dt, world: world)

        case .hoverCruise:
            if let target = state.targetX {
                let speed = state.toSpot ? hoverRushSpeed : hoverSpeed
                if approach(target, by: speed * dt) { arrive(world: world, rng: &rng) }
            } else {
                cruise(dt: dt, world: world)
                if done { wanderInAir(world: world, rng: &rng) }
            }

        case .boardUp:
            if done {
                state.perch = nil
                let next = state.next ?? .hoverCruise
                state.next = nil
                enter(next, rng: &rng)
            }

        case .boardDown:
            if done {
                let next = state.next ?? .walk
                state.next = nil
                enter(next, rng: &rng)
            }

        case .hangDrop:
            state.thread = min(maxThread, state.thread + threadSpeed * dt)
            if state.thread >= maxThread { set(.hang, duration: random(4, 8, &rng)) }

        case .hang:
            if done && lastDesire == .wander {
                state.next = .hoverCruise
                set(.hangClimb)
            }

        case .hangClimb:
            state.thread = max(0, state.thread - threadSpeed * dt)
            if state.thread <= 0 {
                let next = state.next ?? .hoverCruise
                state.next = nil
                enter(next, rng: &rng)
            }
        }

        faceTheGame(world: world)
        placeFeet(world: world)
    }

    // MARK: Where things are

    /// The spot just right of the notch where he works and watches the chat.
    public func spot(in world: MascotWorld) -> Double {
        let (low, high) = screenBounds(world)
        return min(max(world.anchor.upperBound + halfWidth + spotGap, low), high)
    }

    /// Where idle wandering stays: `roam` points past either side of the notch.
    public func roamRange(in world: MascotWorld) -> ClosedRange<Double> {
        let (low, high) = screenBounds(world)
        let a = min(max(world.anchor.lowerBound - roam, low), high)
        let b = max(min(world.anchor.upperBound + roam, high), a)
        return a...b
    }

    /// He has an edge to stand on at `x` (ignoring the notch).
    public func onGround(_ x: Double, world: MascotWorld) -> Bool {
        let inset = halfWidth * 0.5
        return world.ground.contains { x >= $0.lowerBound + inset - 0.001 && x <= $0.upperBound - inset + 0.001 }
    }

    /// The window top at height `y` that he can stand on at `x`, if there is one.
    public func perch(at x: Double, y: Double, world: MascotWorld, tolerance: Double = 0.5) -> MascotPerch? {
        guard world.context == .windowed else { return nil }
        let inset = halfWidth * 0.5
        return world.perches
            .filter { abs($0.y - y) <= tolerance
                && x >= $0.span.lowerBound + inset - 0.001 && x <= $0.span.upperBound - inset + 0.001 }
            .min { abs($0.y - y) < abs($1.y - y) }
    }

    /// The stretches of edge he can walk on and be seen: the ground minus what the notch hides.
    public func walkSegments(in world: MascotWorld) -> [ClosedRange<Double>] {
        let (low, high) = screenBounds(world)
        let inset = halfWidth * 0.5
        var pieces: [ClosedRange<Double>] = []
        for span in world.ground {
            let a = max(low, span.lowerBound + inset)
            let b = min(high, span.upperBound - inset)
            guard a <= b else { continue }
            if let notch = world.notch {
                let leftEnd = notch.lowerBound - halfWidth - 4
                let rightStart = notch.upperBound + halfWidth + 4
                if a < leftEnd { pieces.append(a...min(b, leftEnd)) }
                if b > rightStart { pieces.append(max(a, rightStart)...b) }
            } else {
                pieces.append(a...b)
            }
        }
        return pieces
    }

    private func canLand(at x: Double, world: MascotWorld) -> Bool {
        walkSegments(in: world).contains { $0.contains(x) }
    }

    private func screenBounds(_ world: MascotWorld) -> (Double, Double) {
        let low = margin + halfWidth
        return (low, max(low, world.width - margin - halfWidth))
    }

    // MARK: Reacting to changes

    private func desire(in world: MascotWorld) -> Desire {
        // Work first, then the chat (opening it wakes him up to watch), then your game.
        if world.activity == .thinking { return .spot(.type) }
        if world.activity == .waiting { return .spot(.wave) }
        if world.attention.isChat { return .spot(.watch) }
        if world.gaming { return .game }
        return world.activity == .sleeping ? .sleep : .wander
    }

    private mutating func react(to world: MascotWorld, desire: Desire, contextChanged: Bool,
                                rng: inout some RandomSource) {
        if contextChanged {
            state.lift = 0
            // Window tops, hops and swings belong to the windows that were there: start over on the edge.
            // (He fades in after a context change, so this is not seen.)
            if state.perch != nil || state.pose.isTraveling {
                state.perch = nil
                state.feetY = nil
                state.travel = nil
                if world.context == .desktop { enter(.hoverCruise, rng: &rng) } else { set(.stand) }
            }
            if world.context != .desktop {
                // The spider act is for the desktop only.
                if state.pose.isHanging {
                    state.thread = 0
                    state.next = nil
                    set(.hoverCruise)
                }
                // He fades in after a context change: moving him out from behind the notch is not seen.
                state.x = outsideNotch(state.x, world: world)
            } else if !state.pose.isHanging {
                state.thread = 0
            }
            let (low, high) = screenBounds(world)
            state.x = min(max(state.x, low), high)
        }

        if state.pose.isTraveling {
            // Finish the hop or swing first, then see to it.
            switch desire {
            case .spot(let pose): goToSpot(then: pose, world: world)
            case .sleep: clearGoal(); state.travel?.then = .sleep
            case .game: clearGoal(); state.travel?.then = .watch
            case .wander: clearGoal(); state.travel?.then = nil
            }
            return
        }

        switch desire {
        case .spot(let pose):
            goToSpot(then: pose, world: world)

        case .game:
            clearGoal()
            switch state.pose {
            case .boardUp: state.next = .hoverWatch
            case .boardDown: state.next = .watch
            default:
                if state.pose.isHanging {
                    state.next = .hoverWatch
                    set(.hangClimb)
                } else {
                    set(state.pose.isHover ? .hoverWatch : .watch)
                }
            }

        case .sleep:
            clearGoal()
            switch state.pose {
            case .boardUp: state.next = .hoverSleep
            case .boardDown: state.next = .sleep
            default:
                if state.pose.isHanging {
                    state.next = nil
                    set(.hangSleep)
                } else {
                    set(state.pose.isHover ? .hoverSleep : .sleep)
                }
            }

        case .wander:
            clearGoal()
            if state.pose.isHanging {
                // Woke up while dangling: hang around a bit, then climb.
                state.next = nil
                if state.thread < maxThread { set(.hangDrop) } else { set(.hang, duration: random(2, 4, &rng)) }
            } else if state.pose.isBoarding {
                state.next = nil
            } else if state.pose.isHover {
                if contextChanged && world.context != .desktop && canLand(at: state.x, world: world) {
                    boardDown(then: .walk)
                } else {
                    set(.hoverCruise, duration: random(4, 9, &rng))
                }
            } else {
                set(.walk, duration: random(3, 7, &rng))
            }
        }
    }

    private mutating func goToSpot(then pose: MascotPose, world: MascotWorld) {
        state.toSpot = true
        state.arrive = pose
        state.targetX = spot(in: world)
        // In the air: carries on once he lands.
        if state.pose.isTraveling { return }
        if state.perch != nil && !state.pose.isBoarding {
            leavePerch(world: world)
            return
        }
        switch state.pose {
        case .hangClimb: state.next = .hoverCruise
        case .boardUp: state.next = .hoverCruise
        case .boardDown: state.next = .run
        default:
            if state.pose.isHanging {
                state.next = .hoverCruise
                set(.hangClimb)
            } else {
                set(state.pose.isHover ? .hoverCruise : .run)
            }
        }
    }

    private mutating func arrive(world: MascotWorld, rng: inout some RandomSource) {
        let pose = state.arrive
        let wasOnEdge = state.pose.isOnEdge
        if state.toSpot {
            // Face the notch (and the chat in it).
            state.facing = state.x >= world.notchCenter ? -1 : 1
        }
        clearGoal()
        guard let pose else {
            if wasOnEdge { wanderOnEdge(world: world, rng: &rng) } else { enter(.hoverCruise, rng: &rng) }
            return
        }
        if pose == .hangDrop {
            set(.hangDrop)
        } else if wasOnEdge {
            enter(pose, rng: &rng)
        } else if canLand(at: state.x, world: world) {
            boardDown(then: pose)
        } else {
            enter(pose.airborne, rng: &rng)
        }
    }

    /// The notch grew over him: if it hides him completely, pop out at its nearer side.
    private mutating func keepVisible(world: MascotWorld) {
        // Running across: he passes behind the notch like a tunnel instead of jumping past it.
        guard world.context != .desktop, state.pose.isOnEdge, state.pose != .run, state.perch == nil,
              let notch = world.notch else { return }
        guard state.x - halfWidth >= notch.lowerBound, state.x + halfWidth <= notch.upperBound else { return }
        let left = notch.lowerBound - halfWidth - 4
        let right = notch.upperBound + halfWidth + 4
        var aim = state.targetX ?? state.x
        if state.targetX == nil, case .spot = lastDesire { aim = spot(in: world) }
        let (low, high) = screenBounds(world)
        state.x = min(max(abs(aim - left) <= abs(aim - right) ? left : right, low), high)
        // Working or watching: finish the way to the spot on foot.
        if state.targetX == nil, case .spot(let pose) = lastDesire { goToSpot(then: pose, world: world) }
    }

    /// The spot moved (the notch opened or grew): run over to it again.
    private mutating func keepAtSpot(world: MascotWorld) {
        guard case .spot(let pose) = lastDesire, state.targetX == nil,
              !state.pose.isBoarding, !state.pose.isHanging, !state.pose.isTraveling else { return }
        if abs(state.x - spot(in: world)) > spotTolerance || state.perch != nil { goToSpot(then: pose, world: world) }
    }

    /// Get on the board where the edge ends under him; get off where there is one to stand on.
    private mutating func settle(world: MascotWorld) {
        guard state.targetX == nil, !state.pose.isBoarding, !state.pose.isHanging, !state.pose.isTraveling else { return }
        if let y = state.perch, !state.pose.isHover {
            // The window moved: ride along. It closed, slid away or got covered: the board picks him up.
            if let found = perch(at: state.x, y: y, world: world, tolerance: 40) {
                state.perch = found.y
            } else {
                boardUpFromPerch(then: state.pose.airborne, world: world)
            }
            return
        }
        let ground = onGround(state.x, world: world)
        if state.pose.isOnEdge {
            if !ground { boardUp(then: state.pose.airborne) }
        } else if ground {
            // Busy or asleep on the board over a window: get off and do it on the edge.
            let busy = state.pose == .hoverType || state.pose == .hoverWave || state.pose == .hoverWatch
                || state.pose == .hoverSleep
            if world.context == .fullscreen || (busy && canLand(at: state.x, world: world)) {
                boardDown(then: state.pose.grounded)
            }
        } else if state.pose == .hoverSleep, world.context == .windowed,
                  let below = world.perches.filter({ $0.y > world.edgeY }).compactMap({ perch(at: state.x, y: $0.y, world: world) })
                      .min(by: { $0.y < $1.y }) {
            // Fell asleep on the board over a window lower down: hop onto its top and sleep there.
            startTravel(.hop, to: state.x, landing: .perch(below.y), world: world)
            state.travel?.then = .sleep
        }
    }

    /// Mid-air, the place he is jumping to moved or went away (its window moved, closed or got covered):
    /// follow it when it only moved a little, else jump on to a window top below or the board.
    private mutating func checkLanding(world: MascotWorld) {
        guard state.pose.isTraveling, var travel = state.travel else { return }
        switch travel.end {
        case .board:
            return
        case .edge:
            if onGround(travel.to.x, world: world) { return }
        case .perch(let y):
            if let found = perch(at: travel.to.x, y: y, world: world, tolerance: 40) {
                guard found.y != y else { return }
                travel.end = .perch(found.y)
                travel.to.y = found.y
                travel.apex = min(travel.apex, found.y)
                state.travel = travel
                return
            }
        }
        let feet = state.feetY ?? travel.position(at: state.progress).y
        var landing = MascotFooting.board
        if world.context == .windowed,
           let below = world.perches.filter({ $0.y >= feet }).compactMap({ perch(at: travel.to.x, y: $0.y, world: world) })
               .min(by: { $0.y < $1.y }) {
            landing = .perch(below.y)
        }
        state.feetY = feet
        // He lets go of the web, if he was swinging: from here on it is a plain jump.
        startTravel(.hop, to: travel.to.x, landing: landing, world: world)
        state.travel?.then = travel.then
    }

    private mutating func clearGoal() {
        state.targetX = nil
        state.arrive = nil
        state.toSpot = false
    }

    // MARK: Wandering

    private mutating func wanderOnEdge(world: MascotWorld, rng: inout some RandomSource) {
        guard lastDesire == .wander else { return }
        // Now and then: down onto another window, or back up to the menu bar.
        if world.context == .windowed && !world.perches.isEmpty && rng.nextUnit() < 0.2,
           let (x, footing) = hopTarget(world: world, rng: &rng) {
            startTravel(.hop, to: x, landing: footing, world: world)
            return
        }
        if state.perch != nil && rng.nextUnit() < 0.05 {
            boardUpFromPerch(then: .hoverCruise, world: world)
            return
        }
        if trySwing(world: world, rng: &rng) { return }

        let roll = rng.nextUnit()
        if state.perch != nil {
            // On a window top: mostly looking into the window, and the odd nap.
            switch roll {
            case ..<0.28:
                if rng.nextUnit() < 0.3 { state.facing *= -1 }
                set(.walk, duration: random(2, 5, &rng))
            case ..<0.58: set(.peer, duration: random(3, 7, &rng))
            case ..<0.70: set(.stand, duration: random(2, 4, &rng))
            case ..<0.78: set(.lookAround, duration: random(2, 3.5, &rng))
            case ..<0.84: set(.jump, duration: 0.6)
            case ..<0.94: set(.sit, duration: random(3, 6, &rng))
            default: set(.sleep, duration: random(6, 12, &rng))
            }
            return
        }
        switch roll {
        case ..<0.42:
            if rng.nextUnit() < 0.3 { state.facing *= -1 }
            set(.walk, duration: random(3, 8, &rng))
        case ..<0.52: set(.stand, duration: random(1.5, 3, &rng))
        case ..<0.67: set(.lookAround, duration: random(2, 3.5, &rng))
        case ..<0.79: set(.jump, duration: 0.6)
        case ..<0.87: set(.wave, duration: 1.6)
        case ..<0.93: set(.sit, duration: random(3, 6, &rng))
        // Over a window he can look down into it.
        case ..<0.97 where world.context == .windowed: set(.peer, duration: 2 + 3 * (roll - 0.93) / 0.04)
        default: set(.sit, duration: random(3, 6, &rng))
        }
    }

    private mutating func wanderInAir(world: MascotWorld, rng: inout some RandomSource) {
        guard lastDesire == .wander else { return }
        if trySwing(world: world, rng: &rng) { return }
        // Jump off the board onto a window lower down.
        if world.context == .windowed && !world.perches.isEmpty && rng.nextUnit() < 0.4,
           let (x, footing) = hopTarget(world: world, rng: &rng) {
            startTravel(.hop, to: x, landing: footing, world: world)
            return
        }
        let roll = rng.nextUnit()
        if world.context == .desktop {
            if roll < 0.45 {
                state.targetX = world.notchCenter
                state.arrive = .hangDrop
                set(.hoverCruise)
                return
            }
            if roll < 0.75 { state.facing *= -1 }
        } else {
            // Over a window: land on it now and then, or fly over to one.
            if roll < 0.5 && canLand(at: state.x, world: world) {
                boardDown(then: .walk)
                return
            }
            if roll < 0.7, let target = landingSpot(world: world, rng: &rng) {
                state.targetX = target
                state.arrive = .walk
                set(.hoverCruise)
                return
            }
            if roll < 0.85 { state.facing *= -1 }
        }
        set(.hoverCruise, duration: random(4, 9, &rng))
    }

    /// A random place on a window top within roaming distance.
    private func landingSpot(world: MascotWorld, rng: inout some RandomSource) -> Double? {
        let roam = roamRange(in: world)
        let pieces = walkSegments(in: world).compactMap { segment -> ClosedRange<Double>? in
            let a = max(segment.lowerBound, roam.lowerBound), b = min(segment.upperBound, roam.upperBound)
            return a <= b ? a...b : nil
        }
        guard !pieces.isEmpty else { return nil }
        let piece = pieces[min(pieces.count - 1, Int(rng.nextUnit() * Double(pieces.count)))]
        return random(piece.lowerBound, piece.upperBound, &rng)
    }

    // MARK: Movement

    private mutating func moveOnEdge(speed: Double, dt: Double, world: MascotWorld, rng: inout some RandomSource) {
        let x = state.x
        if let y = state.perch {
            // Along the window top, end to end (no roaming limit: he got here on purpose).
            guard let current = perch(at: x, y: y, world: world) else { return }
            let (screenLow, screenHigh) = screenBounds(world)
            let inset = halfWidth * 0.5
            let low = max(screenLow, current.span.lowerBound + inset)
            let high = min(screenHigh, current.span.upperBound - inset)
            guard low <= high else { return }
            let next = x + Double(state.facing) * speed * dt
            if next < low {
                state.x = low
                reachedPerchEnd(going: -1, world: world, rng: &rng)
            } else if next > high {
                state.x = high
                reachedPerchEnd(going: 1, world: world, rng: &rng)
            } else {
                state.x = next
            }
            return
        }
        let segments = walkSegments(in: world)
        guard let segment = segments.first(where: { $0.contains(x) }) else {
            // Partly behind the notch (it just grew): walk out to where he can be seen.
            guard onGround(x, world: world),
                  let nearest = segments.min(by: { distance(x, $0) < distance(x, $1) }) else { return }
            _ = approach(min(max(x, nearest.lowerBound), nearest.upperBound), by: speed * dt)
            return
        }
        // Stay within roaming distance of the notch.
        let roam = roamRange(in: world)
        if x < roam.lowerBound && state.facing < 0 { state.facing = 1 }
        if x > roam.upperBound && state.facing > 0 { state.facing = -1 }
        let low = x >= roam.lowerBound ? max(segment.lowerBound, roam.lowerBound) : segment.lowerBound
        let high = x <= roam.upperBound ? min(segment.upperBound, roam.upperBound) : segment.upperBound

        let next = x + Double(state.facing) * speed * dt
        if next < low {
            state.x = low
            reachedEnd(going: -1, world: world, rng: &rng)
        } else if next > high {
            state.x = high
            reachedEnd(going: 1, world: world, rng: &rng)
        } else {
            state.x = next
        }
    }

    /// At the end of what he can walk on: off the end of a window he may hop on the board, else turn.
    private mutating func reachedEnd(going direction: Int, world: MascotWorld, rng: inout some RandomSource) {
        let edgeEnds = !onGround(state.x + Double(direction), world: world)
        if edgeEnds && state.pose == .walk && rng.nextUnit() < 0.5 {
            state.facing = direction
            boardUp(then: .hoverCruise)
        } else {
            state.facing = -direction
        }
    }

    /// At the end of a window top: hop on to the next one now and then, else turn.
    private mutating func reachedPerchEnd(going direction: Int, world: MascotWorld, rng: inout some RandomSource) {
        if state.pose == .walk && rng.nextUnit() < 0.4, let (x, footing) = hopTarget(world: world, rng: &rng) {
            startTravel(.hop, to: x, landing: footing, world: world)
        } else {
            state.facing = -direction
        }
    }

    /// Idle flying, within roaming distance of the notch.
    private mutating func cruise(dt: Double, world: MascotWorld) {
        let roam = roamRange(in: world)
        let (screenLow, screenHigh) = screenBounds(world)
        let x = state.x
        if x < roam.lowerBound && state.facing < 0 { state.facing = 1 }
        if x > roam.upperBound && state.facing > 0 { state.facing = -1 }
        let low = x >= roam.lowerBound ? roam.lowerBound : screenLow
        let high = x <= roam.upperBound ? roam.upperBound : screenHigh
        let next = x + Double(state.facing) * hoverSpeed * dt
        if next < low {
            state.x = low
            state.facing = 1
        } else if next > high {
            state.x = high
            state.facing = -1
        } else {
            state.x = next
        }
    }

    private mutating func drift(by dx: Double, world: MascotWorld) {
        let (low, high) = screenBounds(world)
        state.x = min(max(state.x + dx, low), high)
    }

    /// Moves toward `target` by at most `stepSize`; true once there.
    private mutating func approach(_ target: Double, by stepSize: Double) -> Bool {
        let delta = target - state.x
        if abs(delta) <= stepSize {
            state.x = target
            return true
        }
        state.facing = delta > 0 ? 1 : -1
        state.x += Double(state.facing) * stepSize
        return false
    }

    /// Out from behind the notch to the nearer walkable side.
    private func outsideNotch(_ x: Double, world: MascotWorld) -> Double {
        guard let notch = world.notch else { return x }
        let left = notch.lowerBound - halfWidth - 4
        let right = notch.upperBound + halfWidth + 4
        guard x > left && x < right else { return x }
        return x - left <= right - x ? left : right
    }

    private func distance(_ x: Double, _ range: ClosedRange<Double>) -> Double {
        x < range.lowerBound ? range.lowerBound - x : max(0, x - range.upperBound)
    }

    // MARK: Hops and swings

    private var footing: MascotFooting {
        if let y = state.perch { return .perch(y) }
        return state.pose.isHover ? .board : .edge
    }

    private func height(of footing: MascotFooting, world: MascotWorld) -> Double {
        switch footing {
        case .edge: return world.edgeY
        case .perch(let y): return y
        case .board: return world.hoverY
        }
    }

    /// Going from `a` to `b` takes him past the notch.
    private func crossesNotch(_ a: Double, _ b: Double, world: MascotWorld) -> Bool {
        guard let notch = world.notch else { return false }
        return min(a, b) - halfWidth < notch.upperBound && max(a, b) + halfWidth > notch.lowerBound
    }

    /// Somewhere to hop to from where he is: another window top in reach, or (from a window top) the menu bar edge.
    private func hopTarget(world: MascotWorld, rng: inout some RandomSource) -> (Double, MascotFooting)? {
        guard world.context == .windowed else { return nil }
        let (screenLow, screenHigh) = screenBounds(world)
        let inset = halfWidth * 0.5
        let x = state.x
        let reach = max(screenLow, x - hopReach)...max(screenLow, min(screenHigh, x + hopReach))
        // Up at the menu bar edge he would pass behind the notch: hops to or from it stay on his side.
        func besideEdge(_ a: Double, _ b: Double) -> ClosedRange<Double>? {
            guard let notch = world.notch else { return a <= b ? a...b : nil }
            if crossesNotch(x, x, world: world) { return nil }
            let (low, high) = x < notch.lowerBound ? (a, min(b, notch.lowerBound - halfWidth))
                                                   : (max(a, notch.upperBound + halfWidth), b)
            return low <= high ? low...high : nil
        }
        let fromEdge = footing == .edge
        var options: [(ClosedRange<Double>, MascotFooting)] = []
        for perch in world.perches {
            // Not the one he is on.
            if let y = state.perch, abs(perch.y - y) < 1,
               x >= perch.span.lowerBound - 0.001, x <= perch.span.upperBound + 0.001 { continue }
            let a = max(reach.lowerBound, perch.span.lowerBound + inset)
            let b = min(reach.upperBound, perch.span.upperBound - inset)
            if fromEdge {
                if let range = besideEdge(a, b) { options.append((range, .perch(perch.y))) }
            } else if a <= b {
                options.append((a...b, .perch(perch.y)))
            }
        }
        if state.perch != nil {
            for segment in walkSegments(in: world) {
                let a = max(reach.lowerBound, segment.lowerBound), b = min(reach.upperBound, segment.upperBound)
                if let range = besideEdge(a, b) { options.append((range, .edge)) }
            }
        }
        guard !options.isEmpty else { return nil }
        let (range, footing) = options[min(options.count - 1, Int(rng.nextUnit() * Double(options.count)))]
        return (random(range.lowerBound, range.upperBound, &rng), footing)
    }

    /// A rare web swing to one side, when the last one was long enough ago.
    private mutating func trySwing(world: MascotWorld, rng: inout some RandomSource) -> Bool {
        guard world.context != .fullscreen, state.sinceSwing >= swingCooldown, rng.nextUnit() < 0.3 else { return false }
        let (screenLow, screenHigh) = screenBounds(world)
        let roam = roamRange(in: world)
        let distance = random(swingDistance.lowerBound, swingDistance.upperBound, &rng)
        let first = rng.nextUnit() < 0.65 ? state.facing : -state.facing
        for direction in [first, -first] {
            let x = state.x + Double(direction) * distance
            guard x >= max(screenLow, roam.lowerBound), x <= min(screenHigh, roam.upperBound) else { continue }
            // Stays on one side of the notch.
            if crossesNotch(state.x, x, world: world) { continue }
            // Lands on a window top or the menu bar edge where there is one, else back on the board.
            let landing: MascotFooting
            if world.context == .windowed,
               let below = perch(at: x, y: world.hoverY + 30, world: world, tolerance: .infinity),
               below.y > world.hoverY {
                landing = .perch(below.y)
            } else if world.context == .windowed && canLand(at: x, world: world) {
                landing = .edge
            } else {
                landing = .board
            }
            startTravel(.swing, to: x, landing: landing, world: world)
            return true
        }
        return false
    }

    private mutating func startTravel(_ pose: MascotPose, to x: Double, landing: MascotFooting, world: MascotWorld) {
        let start = footing
        let from = MascotPoint(x: state.x, y: state.feetY ?? height(of: start, world: world))
        let to = MascotPoint(x: x, y: height(of: landing, world: world))
        var travel = MascotTravel(from: from, to: to, start: start, end: landing)
        let dx = abs(to.x - from.x)
        let duration: Double
        if pose == .swing {
            travel.anchor = MascotPoint(x: (from.x + to.x) / 2, y: world.edgeY)
            duration = 1.3 + dx / 500
            state.sinceSwing = 0
        } else {
            // Keep his head on screen at the top of the hop.
            travel.apex = max(min(from.y, to.y) - (18 + 0.1 * dx), halfWidth * 1.3)
            // Passing under the notch: no higher than the hoverboard (which clears it), or he vanishes behind it.
            if crossesNotch(from.x, to.x, world: world) {
                travel.apex = max(travel.apex, min(world.hoverY, from.y, to.y))
            }
            let rise = max(0, from.y - travel.apex), fall = max(0, to.y - travel.apex)
            duration = max(0.4, (2 * rise / gravity).squareRoot() + (2 * fall / gravity).squareRoot())
        }
        if dx > 1 { state.facing = to.x > from.x ? 1 : -1 }
        state.travel = travel
        state.perch = nil
        set(pose, duration: duration)
    }

    private mutating func land(world: MascotWorld, rng: inout some RandomSource) {
        guard let travel = state.travel else { return }
        state.travel = nil
        let (low, high) = screenBounds(world)
        state.x = min(max(travel.to.x, low), high)
        state.feetY = nil
        if case .perch(let y) = travel.end { state.perch = y } else { state.perch = nil }
        let onBoard = travel.end == .board
        if state.targetX != nil {
            // Work came up on the way: on to the spot.
            if onBoard {
                set(.hoverCruise)
            } else if state.perch != nil {
                leavePerch(world: world)
            } else {
                set(.run)
            }
            return
        }
        if let then = travel.then {
            enter(onBoard ? then.airborne : then.grounded, rng: &rng)
        } else if onBoard {
            set(.hoverCruise, duration: random(4, 9, &rng))
        } else {
            set(.stand, duration: random(0.6, 1.4, &rng))
        }
    }

    /// Off a window top toward `targetX`: a hop when it is on the menu bar edge, else up on the board.
    private mutating func leavePerch(world: MascotWorld) {
        if let target = state.targetX, canLand(at: target, world: world) {
            startTravel(.hop, to: target, landing: .edge, world: world)
        } else {
            boardUpFromPerch(then: .hoverCruise, world: world)
        }
    }

    /// The board picks him up from a window top; the way up takes longer the lower the window is.
    private mutating func boardUpFromPerch(then next: MascotPose?, world: MascotWorld) {
        let climb = abs((state.perch ?? world.edgeY) - world.hoverY)
        state.next = next
        set(.boardUp, duration: boardDuration + min(1.2, climb / 500))
    }

    /// Gaming: face the pointer while watching.
    private mutating func faceTheGame(world: MascotWorld) {
        guard lastDesire == .game, state.pose == .watch || state.pose == .hoverWatch,
              let cursor = world.cursor, abs(cursor.x - state.x) > 24 else { return }
        state.facing = cursor.x > state.x ? 1 : -1
    }

    /// Feet on the window top he stands on (or rising from it on the board); the usual heights elsewhere.
    private mutating func placeFeet(world: MascotWorld) {
        if state.pose.isTraveling {
            if let travel = state.travel { state.feetY = travel.position(at: state.progress).y }
            return
        }
        state.travel = nil
        guard let y = state.perch, !state.pose.isHover else {
            state.perch = nil
            state.feetY = nil
            return
        }
        if state.pose == .boardUp {
            state.feetY = y + (world.hoverY - y) * state.pose.airLift(progress: state.progress)
        } else {
            state.feetY = y
        }
    }

    // MARK: Helpers

    private mutating func boardUp(then next: MascotPose?) {
        state.next = next
        set(.boardUp, duration: boardDuration)
    }

    private mutating func boardDown(then next: MascotPose?) {
        state.next = next
        set(.boardDown, duration: boardDuration)
    }

    /// Takes a pose with the duration it normally has.
    private mutating func enter(_ pose: MascotPose, rng: inout some RandomSource) {
        switch pose {
        case .walk:
            set(.walk, duration: random(3, 7, &rng))
        case .run where state.targetX == nil:
            set(.walk, duration: random(3, 7, &rng))
        case .hoverCruise:
            set(.hoverCruise, duration: state.targetX == nil ? random(4, 9, &rng) : .infinity)
        default:
            set(pose)
        }
    }

    private mutating func set(_ pose: MascotPose, duration: Double = .infinity) {
        state.pose = pose
        state.elapsed = 0
        state.duration = duration
        if pose != .jump { state.lift = 0 }
    }

    private func random(_ low: Double, _ high: Double, _ rng: inout some RandomSource) -> Double {
        low + (high - low) * rng.nextUnit()
    }
}
