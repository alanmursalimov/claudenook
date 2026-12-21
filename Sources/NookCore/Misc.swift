import Foundation

// MARK: - Models

public struct ClaudeModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let short: String
    public let blurb: String

    public static let all: [ClaudeModel] = [
        ClaudeModel(id: "claude-opus-5-6", name: "Claude Opus 5.6", short: "Opus 5.6",
                    blurb: "Smart and quick, great default"),
        ClaudeModel(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", short: "Sonnet 5.6",
                    blurb: "Fast everyday help"),
        ClaudeModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", short: "Haiku 5.5",
                    blurb: "Fastest for quick answers"),
        ClaudeModel(id: "claude-fable-5-2", name: "Claude Fable 5.2", short: "Fable 5.2",
                    blurb: "Most capable, slower"),
    ]

    public static let defaultID = "claude-opus-5-6"

    public static func named(_ id: String) -> ClaudeModel {
        all.first { $0.id == id } ?? all[0]
    }

    /// Models the picker used to offer, and what took their place.
    private static let replaced = [
        "claude-opus-5-5": "claude-opus-5-6",
        "claude-sonnet-5-5": "claude-sonnet-5-6",
    ]

    /// The model to use for a saved choice: a replaced model becomes its successor, none is the default.
    public static func migrated(_ savedID: String?) -> String {
        guard let savedID else { return defaultID }
        return replaced[savedID] ?? savedID
    }
}

// MARK: - Message formatting

public enum MessageSegment: Equatable, Sendable {
    case text(String)
    case code(language: String?, code: String)
}

public enum MessageFormatter {
    /// Splits a reply into prose and fenced code blocks. An unclosed fence (still streaming) counts as code.
    public static func segments(_ text: String) -> [MessageSegment] {
        var result: [MessageSegment] = []
        var prose: [String] = []
        var code: [String] = []
        var language: String?
        var inCode = false

        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { result.append(.text(joined)) }
            prose = []
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    result.append(.code(language: language, code: code.joined(separator: "\n")))
                    code = []
                    language = nil
                    inCode = false
                } else {
                    flushProse()
                    let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = lang.isEmpty ? nil : lang
                    inCode = true
                }
            } else if inCode {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        if inCode {
            result.append(.code(language: language, code: code.joined(separator: "\n")))
        } else {
            flushProse()
        }
        return result
    }
}

// MARK: - Focus timer

public struct FocusTimer: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable { case off, focus, rest }

    public var focusLength: TimeInterval
    public var restLength: TimeInterval
    public private(set) var phase: Phase = .off
    public private(set) var phaseStart = Date.distantPast
    public private(set) var completedRounds = 0

    public init(focusLength: TimeInterval = 25 * 60, restLength: TimeInterval = 5 * 60) {
        self.focusLength = focusLength
        self.restLength = restLength
    }

    public mutating func start(at now: Date) {
        phase = .focus
        phaseStart = now
    }

    public mutating func stop() {
        phase = .off
    }

    public func remaining(at now: Date) -> TimeInterval {
        switch phase {
        case .off: return 0
        case .focus: return max(0, focusLength - now.timeIntervalSince(phaseStart))
        case .rest: return max(0, restLength - now.timeIntervalSince(phaseStart))
        }
    }

    /// Moves to the next phase when the current one ran out. Returns true if the phase changed.
    @discardableResult
    public mutating func tick(at now: Date) -> Bool {
        guard phase != .off, remaining(at: now) <= 0 else { return false }
        if phase == .focus {
            completedRounds += 1
            phase = .rest
            phaseStart = phaseStart.addingTimeInterval(focusLength)
        } else {
            phase = .focus
            phaseStart = phaseStart.addingTimeInterval(restLength)
        }
        // If the Mac slept through a whole phase, restart from now.
        if remaining(at: now) <= 0 { phaseStart = now }
        return true
    }
}

// MARK: - CPU load

public struct CPUTicks: Equatable, Sendable {
    public var user: UInt64
    public var system: UInt64
    public var idle: UInt64
    public var nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    /// Busy share (0...1) between two samples.
    public static func usage(from old: CPUTicks, to new: CPUTicks) -> Double {
        let busy = Double((new.user &- old.user) &+ (new.system &- old.system) &+ (new.nice &- old.nice))
        let idle = Double(new.idle &- old.idle)
        let total = busy + idle
        return total > 0 ? min(1, max(0, busy / total)) : 0
    }
}

// MARK: - Formatting

public enum Elapsed {
    /// "0:07", "12:30", "1:02:03"
    public static func string(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
