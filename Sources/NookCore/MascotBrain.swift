import Foundation

public enum MascotPose: String, Sendable, CaseIterable {
    // Standing on an edge: the bottom of the menu bar, or the border of the black strip.
    case walk, stand, lookAround, jump, wave, sit, type, sleep
    // Desktop: on the hoverboard.
    case hoverCruise, hoverType, hoverWave, hoverSleep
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
        case .hoverCruise, .hoverType, .hoverWave, .hoverSleep: return true
        default: return false
        }
    }

    public var isAsleep: Bool {
        self == .sleep || self == .hoverSleep || self == .hangSleep
    }
}

public struct MascotWorld: Equatable, Sendable {
    /// Screen width in points.
    public var width: Double
    /// Horizontal extent of the notch (including anything drawn around it right now),
    /// nil when nothing covers the top of the screen.
    public var notch: ClosedRange<Double>?
    public var context: ScreenContext
    public var activity: Activity

    public init(width: Double, notch: ClosedRange<Double>?, context: ScreenContext, activity: Activity) {
        self.width = width
        self.notch = notch
        self.context = context
        self.activity = activity
    }

    public var notchCenter: Double {
        notch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? width / 2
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
    /// Where the hoverboard is heading (the notch, before dropping down).
    public var targetX: Double?
    /// Pose to take after climbing back up the thread.
    public var next: MascotPose?

    public init(x: Double, facing: Int = 1, pose: MascotPose = .stand) {
        self.x = x
        self.facing = facing
        self.pose = pose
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
    public var hoverSpeed = 58.0
    public var threadSpeed = 36.0
    public var maxThread = 44.0

    public var state: MascotState
    private var lastContext: ScreenContext?
    private var lastActivity: Activity?

    public init(x: Double = 200) {
        state = MascotState(x: x)
    }

    public mutating func step(dt: Double, world: MascotWorld, rng: inout some RandomSource) {
        if world.context != lastContext || world.activity != lastActivity {
            let contextChanged = world.context != lastContext
            lastContext = world.context
            lastActivity = world.activity
            react(to: world, contextChanged: contextChanged, rng: &rng)
        }

        // The notch can grow (live activity, open panel): never stay hidden behind it.
        if world.context != .desktop {
            state.x = snapToEdge(state.x, world: world)
        }

        state.elapsed += dt
        let done = state.elapsed >= state.duration

        switch state.pose {
        case .walk:
            moveOnEdge(by: Double(state.facing) * walkSpeed * dt, world: world)
            if done { wanderOnEdge(world: world, rng: &rng) }

        case .jump:
            let t = min(1, state.elapsed / state.duration)
            state.lift = sin(Double.pi * t) * 14
            moveOnEdge(by: Double(state.facing) * walkSpeed * 1.4 * dt, world: world)
            if done {
                state.lift = 0
                set(.walk, duration: random(2, 5, &rng))
            }

        case .stand, .lookAround, .wave, .sit:
            if done { wanderOnEdge(world: world, rng: &rng) }

        case .type, .sleep, .hoverSleep, .hangSleep, .hoverWave:
            break

        case .hoverType:
            // Drift a little while working.
            moveHover(by: sin(state.elapsed * 0.6) * 8 * dt, world: world)

        case .hoverCruise:
            if let target = state.targetX {
                let delta = target - state.x
                let stepSize = hoverSpeed * dt
                if abs(delta) <= stepSize {
                    state.x = target
                    state.targetX = nil
                    set(.hangDrop)
                } else {
                    state.facing = delta > 0 ? 1 : -1
                    state.x += Double(state.facing) * stepSize
                }
            } else {
                moveHover(by: Double(state.facing) * hoverSpeed * dt, world: world)
                if done { wanderOnDesktop(world: world, rng: &rng) }
            }

        case .hangDrop:
            state.thread = min(maxThread, state.thread + threadSpeed * dt)
            if state.thread >= maxThread { set(.hang, duration: random(4, 8, &rng)) }

        case .hang:
            if done && world.activity == .idle {
                state.next = .hoverCruise
                set(.hangClimb)
            }

        case .hangClimb:
            state.thread = max(0, state.thread - threadSpeed * dt)
            if state.thread <= 0 {
                let next = state.next ?? .hoverCruise
                state.next = nil
                set(next, duration: next == .hoverCruise ? random(4, 9, &rng) : .infinity)
            }
        }
    }

    // MARK: Reacting to changes

    private mutating func react(to world: MascotWorld, contextChanged: Bool, rng: inout some RandomSource) {
        switch world.context {
        case .windowed, .fullscreen:
            state.thread = 0
            state.lift = 0
            state.targetX = nil
            state.next = nil
            if contextChanged { state.x = snapToEdge(state.x, world: world) }
            switch world.activity {
            case .thinking: set(.type)
            case .waiting: set(.wave)
            case .sleeping: set(.sleep)
            case .idle: set(.walk, duration: random(3, 7, &rng))
            }

        case .desktop:
            state.lift = 0
            if contextChanged {
                state.thread = 0
                state.targetX = nil
                state.next = nil
                state.x = min(max(state.x, margin + halfWidth), world.width - margin - halfWidth)
            }
            let hanging = !contextChanged && state.pose.isHanging
            switch world.activity {
            case .thinking:
                hanging ? climb(then: .hoverType) : set(.hoverType)
            case .waiting:
                hanging ? climb(then: .hoverWave) : set(.hoverWave)
            case .sleeping:
                if hanging {
                    state.next = nil
                    set(.hangSleep)
                } else {
                    state.targetX = nil
                    set(.hoverSleep)
                }
            case .idle:
                if hanging {
                    // Woke up while dangling: hang around a bit, then climb.
                    state.next = nil
                    if state.thread < maxThread { set(.hangDrop) } else { set(.hang, duration: random(2, 4, &rng)) }
                } else {
                    state.targetX = nil
                    set(.hoverCruise, duration: random(4, 9, &rng))
                }
            }
        }
    }

    private mutating func climb(then next: MascotPose) {
        state.next = next
        set(.hangClimb)
    }

    // MARK: Wandering

    private mutating func wanderOnEdge(world: MascotWorld, rng: inout some RandomSource) {
        guard world.activity == .idle else { return }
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

    private mutating func wanderOnDesktop(world: MascotWorld, rng: inout some RandomSource) {
        guard world.activity == .idle else { return }
        let roll = rng.nextUnit()
        if roll < 0.45 {
            state.targetX = world.notchCenter
            set(.hoverCruise)
        } else {
            if roll < 0.75 { state.facing *= -1 }
            set(.hoverCruise, duration: random(4, 9, &rng))
        }
    }

    // MARK: Movement

    private mutating func moveOnEdge(by dx: Double, world: MascotWorld) {
        let segment = edgeSegment(containing: state.x, world: world)
        let next = state.x + dx
        if next < segment.lowerBound {
            state.x = segment.lowerBound
            state.facing = 1
        } else if next > segment.upperBound {
            state.x = segment.upperBound
            state.facing = -1
        } else {
            state.x = next
        }
    }

    private mutating func moveHover(by dx: Double, world: MascotWorld) {
        let low = margin + halfWidth
        let high = world.width - margin - halfWidth
        let next = state.x + dx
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

    /// The stretch of edge he can walk on: the notch hides anything drawn behind it.
    func edgeSegment(containing x: Double, world: MascotWorld) -> ClosedRange<Double> {
        let low = margin + halfWidth
        let high = max(low, world.width - margin - halfWidth)
        guard let notch = world.notch else { return low...high }
        let leftEnd = max(low, notch.lowerBound - halfWidth - 4)
        let rightStart = min(high, notch.upperBound + halfWidth + 4)
        return x < (notch.lowerBound + notch.upperBound) / 2 ? low...leftEnd : rightStart...high
    }

    private func snapToEdge(_ x: Double, world: MascotWorld) -> Double {
        let segment = edgeSegment(containing: x, world: world)
        return min(max(x, segment.lowerBound), segment.upperBound)
    }

    // MARK: Helpers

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
