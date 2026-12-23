import AppKit
import SwiftUI
import NookCore

/// The weather in a city the user typed in Settings. Nothing is asked for until then.
final class WeatherModel: ObservableObject {
    static let shared = WeatherModel()

    private static let placeKey = "boxWeatherPlace"
    /// Open-Meteo's own numbers change every 15 minutes.
    private static let maxAge: TimeInterval = 25 * 60
    private static let retryAfter: TimeInterval = 2 * 60

    @Published private(set) var place: WeatherPlace?
    /// The last good answer; stays when a later request fails.
    @Published private(set) var report: WeatherReport?
    @Published private(set) var failed = false

    /// Cities matching the last search in Settings.
    @Published private(set) var matches: [WeatherPlace] = []
    @Published private(set) var isSearching = false
    @Published private(set) var searchMessage: String?

    private var users = 0
    private var timer: Timer?
    private var fetchedAt: Date?
    private var triedAt: Date?
    private var loading = false
    private var searches = 0

    private init() {
        place = WidgetDefaults.load(Self.placeKey)
    }

    /// °F or °C, as macOS shows temperatures.
    var usesFahrenheit: Bool {
        WeatherText.usesFahrenheit(region: Locale.current.region?.identifier,
                                   preference: UserDefaults.standard.string(forKey: "AppleTemperatureUnit"))
    }

    // MARK: While on screen

    func start() {
        users += 1
        guard timer == nil else { return }
        refreshIfNeeded()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.refreshIfNeeded() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    private func refreshIfNeeded() {
        guard users > 0, !loading, let place, let url = WeatherAPI.forecastURL(for: place) else { return }
        let now = Date()
        if let fetchedAt, now.timeIntervalSince(fetchedAt) < Self.maxAge { return }
        if let triedAt, now.timeIntervalSince(triedAt) < Self.retryAfter { return }
        triedAt = now
        loading = true
        WidgetNetwork.load(url) { [weak self] data in
            guard let self else { return }
            self.loading = false
            guard self.place == place else {
                self.refreshIfNeeded()
                return
            }
            if let report = data.flatMap({ WeatherAPI.report(from: $0) }) {
                self.report = report
                self.fetchedAt = Date()
                self.failed = false
            } else {
                self.failed = true
            }
        }
    }

    // MARK: Choosing a city

    func search(_ text: String) {
        let city = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        guard !city.isEmpty, let url = WeatherAPI.searchURL(city: city, language: language) else { return }
        searches += 1
        let search = searches
        isSearching = true
        searchMessage = nil
        matches = []
        WidgetNetwork.load(url) { [weak self] data in
            guard let self, self.searches == search else { return }
            self.isSearching = false
            guard let places = data.flatMap({ WeatherAPI.places(from: $0) }) else {
                self.searchMessage = "Can't reach Open-Meteo right now."
                return
            }
            self.matches = places
            if places.isEmpty { self.searchMessage = "No city found with that name." }
        }
    }

    func choose(_ newPlace: WeatherPlace?) {
        searches += 1
        isSearching = false
        matches = []
        searchMessage = nil
        guard newPlace != place else { return }
        place = newPlace
        report = nil
        fetchedAt = nil
        triedAt = nil
        failed = false
        if let newPlace {
            WidgetDefaults.save(newPlace, Self.placeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.placeKey)
        }
        refreshIfNeeded()
    }
}

// MARK: - Card

struct WeatherWidget: View {
    let size: BoxCardSize
    @ObservedObject private var weather = WeatherModel.shared

    var body: some View {
        WidgetCard(size: size) { space in
            content(space)
        }
        .onAppear { weather.start() }
        .onDisappear { weather.stop() }
    }

    @ViewBuilder
    private func content(_ space: CGSize) -> some View {
        if let place = weather.place {
            if let report = weather.report {
                switch size {
                case .compact:
                    WeatherCompact(place: place, report: report, fahrenheit: weather.usesFahrenheit, space: space)
                case .tall:
                    WeatherTall(place: place, report: report, fahrenheit: weather.usesFahrenheit, space: space)
                }
            } else {
                WidgetHint(size: size, symbol: weather.failed ? "wifi.slash" : "cloud.sun",
                           text: weather.failed ? "Can't get the weather right now." : "Looking at the sky…")
            }
        } else {
            WidgetHint(size: size, symbol: "cloud.sun", text: "Choose a city for the weather.",
                       actionTitle: "Open Settings", action: { SettingsWindowController.shared.show() })
        }
    }
}

private struct WeatherSymbol: View {
    let code: Int
    let isDay: Bool
    let size: CGFloat

    var body: some View {
        Image(systemName: WeatherText.symbol(code, isDay: isDay))
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size))
            .foregroundStyle(ClaudeTheme.cream)
    }
}

/// "↑ 24°  ↓ 13°"
private struct WeatherRange: View {
    let report: WeatherReport
    let fahrenheit: Bool

    var body: some View {
        if let high = report.high, let low = report.low {
            HStack(spacing: 5) {
                Text("↑ \(WeatherText.temperature(high, fahrenheit: fahrenheit))").foregroundStyle(ClaudeTheme.secondary)
                Text("↓ \(WeatherText.temperature(low, fahrenheit: fahrenheit))").foregroundStyle(ClaudeTheme.tertiary)
            }
            .font(ClaudeTheme.sans(9.5, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        }
    }
}

private struct WeatherCompact: View {
    let place: WeatherPlace
    let report: WeatherReport
    let fahrenheit: Bool
    let space: CGSize

    var body: some View {
        HStack(spacing: 8) {
            WeatherSymbol(code: report.code, isDay: report.isDay, size: 17)
                .frame(width: 26)
            Text(WeatherText.temperature(report.temperature, fahrenheit: fahrenheit))
                .font(ClaudeTheme.serif(18, weight: .medium))
                .foregroundStyle(ClaudeTheme.cream)
                .fixedSize()
            VStack(alignment: .leading, spacing: 0) {
                Text(place.name)
                    .font(ClaudeTheme.sans(10.5, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.cream)
                Text(WeatherText.condition(report.code))
                    .font(ClaudeTheme.sans(9.5))
                    .foregroundStyle(ClaudeTheme.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if space.width >= 210 {
                WeatherRange(report: report, fahrenheit: fahrenheit)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WeatherTall: View {
    let place: WeatherPlace
    let report: WeatherReport
    let fahrenheit: Bool
    let space: CGSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardTitle(text: place.name, systemImage: "location").lineLimit(1)
            HStack(spacing: 8) {
                Text(WeatherText.temperature(report.temperature, fahrenheit: fahrenheit))
                    .font(ClaudeTheme.serif(32, weight: .medium))
                    .foregroundStyle(ClaudeTheme.cream)
                    .fixedSize()
                Spacer(minLength: 0)
                WeatherSymbol(code: report.code, isDay: report.isDay, size: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(WeatherText.condition(report.code))
                    .font(ClaudeTheme.sans(11, weight: .medium))
                    .foregroundStyle(ClaudeTheme.cream)
                    .lineLimit(1)
                WeatherRange(report: report, fahrenheit: fahrenheit)
            }
            Spacer(minLength: 0)
            hours
        }
    }

    private var hours: some View {
        TimelineView(.everyMinute) { context in
            let count = min(8, max(3, Int(space.width / 40)))
            HStack(spacing: 0) {
                ForEach(report.upcoming(after: context.date, count: count)) { hour in
                    VStack(spacing: 4) {
                        Text(label(hour.date))
                            .font(ClaudeTheme.sans(8.5))
                            .foregroundStyle(ClaudeTheme.tertiary)
                            .fixedSize()
                        WeatherSymbol(code: hour.code, isDay: hour.isDay, size: 11)
                            .frame(height: 13)
                        Text(WeatherText.temperature(hour.temperature, fahrenheit: fahrenheit))
                            .font(ClaudeTheme.sans(9.5, weight: .semibold))
                            .foregroundStyle(ClaudeTheme.cream)
                            .fixedSize()
                    }
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// "15" or "3 PM", in the city's own time.
    private func label(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = TimeZone(secondsFromGMT: report.utcOffset) ?? .current
        return date.formatted(style)
    }
}

// MARK: - Settings

struct WeatherSettingsRows: View {
    @ObservedObject private var weather = WeatherModel.shared
    @State private var text = ""

    var body: some View {
        LabeledContent("Weather") {
            if let place = weather.place {
                HStack {
                    Text(place.region.isEmpty ? place.name : "\(place.name), \(place.region)")
                        .lineLimit(1)
                    Button("Remove") { weather.choose(nil) }
                }
            } else {
                Text("No city yet").foregroundStyle(.secondary)
            }
        }
        LabeledContent("City") {
            HStack {
                TextField("", text: $text, prompt: Text("Zurich"))
                    .frame(width: 180)
                    .onSubmit { weather.search(text) }
                if weather.isSearching {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Search") { weather.search(text) }
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        ForEach(weather.matches, id: \.self) { place in
            HStack {
                Text(place.name)
                Text(place.region).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Choose") {
                    weather.choose(place)
                    text = ""
                }
            }
        }
        if let message = weather.searchMessage {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
        Text("Weather from [Open-Meteo](https://open-meteo.com). Only the city is sent there, never your location.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
