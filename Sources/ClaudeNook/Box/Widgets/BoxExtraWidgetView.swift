import SwiftUI
import NookCore

/// How much room a card gets in the Box.
enum BoxCardSize {
    /// Stacked with others, about 40-75 pt high.
    case compact
    /// A whole column, about 185 pt high.
    case tall
}

/// The cards the user can add to the Box. They fill the frame they are given.
struct BoxExtraWidgetView: View {
    private let widget: BoxWidget
    private let size: BoxCardSize

    init(widget: BoxWidget, size: BoxCardSize) {
        self.widget = widget
        self.size = size
    }

    var body: some View {
        switch widget {
        case .music: MusicWidget(size: size)
        case .weather: WeatherWidget(size: size)
        case .notes: NotesWidget(size: size)
        case .worldClock: WorldClockWidget(size: size)
        case .apps: AppsWidget(size: size)
        case .clipboardHistory: ClipboardHistoryWidget(size: size)
        case .calendar, .system, .airdrop, .focus, .clipboard: EmptyView()
        }
    }
}

/// Form rows for the cards that need choices. Goes inside a Section.
struct BoxWidgetSettings: View {
    init() {}

    var body: some View {
        WeatherSettingsRows()
        WorldClockSettingsRows()
        AppsSettingsRows()
    }
}
