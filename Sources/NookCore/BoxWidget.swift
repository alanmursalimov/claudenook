import Foundation

/// Everything the Box can show. Raw values are saved in the settings: never rename one.
public enum BoxWidget: String, CaseIterable, Codable, Identifiable, Sendable {
    case calendar, system, airdrop, focus, clipboard
    case music, weather, notes, worldClock, apps, clipboardHistory

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .calendar: return "Calendar"
        case .system: return "System"
        case .airdrop: return "AirDrop"
        case .focus: return "Focus timer"
        case .clipboard: return "Ask about clipboard"
        case .music: return "Now playing"
        case .weather: return "Weather"
        case .notes: return "Quick note"
        case .worldClock: return "World clock"
        case .apps: return "Favourite apps"
        case .clipboardHistory: return "Clipboard history"
        }
    }

    /// SF Symbol for the pickers.
    public var symbol: String {
        switch self {
        case .calendar: return "calendar"
        case .system: return "cpu"
        case .airdrop: return "dot.radiowaves.up.forward"
        case .focus: return "timer"
        case .clipboard: return "sparkle"
        case .music: return "music.note"
        case .weather: return "cloud.sun"
        case .notes: return "note.text"
        case .worldClock: return "globe"
        case .apps: return "square.grid.2x2"
        case .clipboardHistory: return "doc.on.clipboard"
        }
    }
}
