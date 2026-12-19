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

    /// Standing on an edge (not flying, hanging or getting on or off the board).
    public var isOnEdge: Bool {
        !isHanging && !isHover && !isBoarding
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

    /// - Parameter ground: nil means the default for the context (everything, or nothing on the desktop).
    public init(width: Double, notch: ClosedRange<Double>?, context: ScreenContext, activity: Activity,
                attention: MascotAttention = .none, ground: [ClosedRange<Double>]? = nil) {
        self.width = width
        self.notch = notch
        self.context = context
        self.activity = activity
        self.attention = attention
        self.ground = ground ?? (context == .desktop ? [] : [0...width])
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

    public var state: MascotState
    private var lastContext: ScreenContext?
    private var lastDesire: Desire?

    /// What he wants to be doing, given the world.
    private enum Desire: Equatable, Sendable {
        case wander
        case sleep
        /// Go to the spot right of the notch and do this (edge version of the pose).
        case spot(MascotPose)
    }

    public init(x: Double = 200) {
        state = MascotState(x: x)
    }

    public mutating func step(dt: Double, world: MascotWorld, rng: inout some RandomSource) {
        state.typing = world.attention.isTyping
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

        state.elapsed += dt
        let done = state.elapsed >= state.duration

        switch state.pose {
        case .walk:
            moveOnEdge(speed: walkSpeed, dt: dt, world: world, rng: &rng)
            if done { wanderOnEdge(world: world, rng: &rng) }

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

        case .stand, .lookAround, .wave, .sit:
            if done { wanderOnEdge(world: world, rng: &rng) }

        case .type, .sleep, .watch, .hoverSleep, .hangSleep, .hoverWave, .hoverWatch:
            break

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
        switch world.activity {
        case .thinking: return .spot(.type)
        case .waiting: return .spot(.wave)
        // Opening the chat wakes him up to watch.
        case .sleeping: return world.attention.isChat ? .spot(.watch) : .sleep
        case .idle: return world.attention.isChat ? .spot(.watch) : .wander
        }
    }

    private mutating func react(to world: MascotWorld, desire: Desire, contextChanged: Bool,
                                rng: inout some RandomSource) {
        if contextChanged {
            state.lift = 0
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

        switch desire {
        case .spot(let pose):
            goToSpot(then: pose, world: world)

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
        guard world.context != .desktop, state.pose.isOnEdge, state.pose != .run, let notch = world.notch else { return }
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
              !state.pose.isBoarding, !state.pose.isHanging else { return }
        if abs(state.x - spot(in: world)) > spotTolerance { goToSpot(then: pose, world: world) }
    }

    /// Get on the board where the edge ends under him; get off where there is one to stand on.
    private mutating func settle(world: MascotWorld) {
        guard state.targetX == nil, !state.pose.isBoarding, !state.pose.isHanging else { return }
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
        }
    }

    private mutating func clearGoal() {
        state.targetX = nil
        state.arrive = nil
        state.toSpot = false
    }

    // MARK: Wandering

    private mutating func wanderOnEdge(world: MascotWorld, rng: inout some RandomSource) {
        guard lastDesire == .wander else { return }
        let roll = rng.nextUnit()
        switch roll {
        case ..<0.42:
            if rng.nextUnit() < 0.3 { state.facing *= -1 }
            set(.walk, duration: random(3, 8, &rng))
        case ..<0.52: set(.stand, duration: random(1.5, 3, &rng))
        case ..<0.67: set(.lookAround, duration: random(2, 3.5, &rng))
        case ..<0.79: set(.jump, duration: 0.6)
        case ..<0.87: set(.wave, duration: 1.6)
        default: set(.sit, duration: random(3, 6, &rng))
        }
    }

    private mutating func wanderInAir(world: MascotWorld, rng: inout some RandomSource) {
        guard lastDesire == .wander else { return }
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
