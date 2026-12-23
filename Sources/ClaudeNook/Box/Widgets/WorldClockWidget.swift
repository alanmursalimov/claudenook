import SwiftUI
import NookCore

/// The cities on the world clock.
final class WorldClockModel: ObservableObject {
    static let shared = WorldClockModel()

    static let limit = 6
    private static let key = "boxWorldClock"

    @Published private(set) var cities: [WorldCity]

    private init() {
        cities = WidgetDefaults.load(Self.key) ?? WorldClock.defaults(local: TimeZone.current.identifier)
    }

    var isFull: Bool { cities.count >= Self.limit }

    func add(_ city: WorldCity) {
        guard !isFull, !cities.contains(city) else { return }
        cities.append(city)
        WidgetDefaults.save(cities, Self.key)
    }

    func remove(_ city: WorldCity) {
        cities.removeAll { $0 == city }
        WidgetDefaults.save(cities, Self.key)
    }
}

// MARK: - Card

struct WorldClockWidget: View {
    let size: BoxCardSize
    @ObservedObject private var clock = WorldClockModel.shared

    var body: some View {
        WidgetCard(size: size) { space in
            if clock.cities.isEmpty {
                WidgetHint(size: size, symbol: "globe", text: "Choose cities for the world clock.",
                           actionTitle: "Open Settings", action: { SettingsWindowController.shared.show() })
            } else {
                TimelineView(.everyMinute) { context in
                    switch size {
                    case .compact: columns(now: context.date, space: space)
                    case .tall: rows(now: context.date)
                    }
                }
            }
        }
    }

    /// Side by side, as many as fit.
    private func columns(now: Date, space: CGSize) -> some View {
        let count = max(1, Int((space.width + 8) / 74))
        return HStack(spacing: 8) {
            ForEach(clock.cities.prefix(count)) { city in
                let time = CityTime(city: city, now: now)
                VStack(alignment: .leading, spacing: 0) {
                    Text(city.name)
                        .font(ClaudeTheme.sans(9, weight: .medium))
                        .foregroundStyle(ClaudeTheme.secondary)
                    Text(time.clock)
                        .font(ClaudeTheme.sans(12.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(ClaudeTheme.cream)
                    if space.height >= 42 {
                        Text(time.day ?? time.offset)
                            .font(ClaudeTheme.sans(8.5))
                            .foregroundStyle(ClaudeTheme.tertiary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("\(city.name): \(time.details)")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rows(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CardTitle(text: "World clock", systemImage: "globe")
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 7) {
                    ForEach(clock.cities) { city in
                        WorldClockRow(city: city, time: CityTime(city: city, now: now))
                    }
                }
            }
        }
    }
}

private struct WorldClockRow: View {
    let city: WorldCity
    let time: CityTime

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(city.name)
                    .font(ClaudeTheme.sans(11, weight: .medium))
                    .foregroundStyle(ClaudeTheme.cream)
                Text(time.details)
                    .font(ClaudeTheme.sans(9))
                    .foregroundStyle(ClaudeTheme.tertiary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Text(time.clock)
                .font(ClaudeTheme.serif(15, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ClaudeTheme.cream)
                .fixedSize()
        }
    }
}

/// What the clock says about one city right now.
private struct CityTime {
    let clock: String
    let offset: String
    let day: String?

    var details: String { day.map { "\($0), \(offset)" } ?? offset }

    init(city: WorldCity, now: Date) {
        let zone = TimeZone(identifier: city.zone) ?? .current
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = zone
        clock = now.formatted(style)
        offset = WorldClock.offsetText(from: .current, to: zone, at: now)
        day = WorldClock.dayText(from: .current, to: zone, at: now)
    }
}

// MARK: - Settings

struct WorldClockSettingsRows: View {
    @ObservedObject private var clock = WorldClockModel.shared
    @State private var text = ""

    var body: some View {
        LabeledContent("World clock") {
            VStack(alignment: .trailing, spacing: 4) {
                if clock.cities.isEmpty { Text("No cities yet").foregroundStyle(.secondary) }
                ForEach(clock.cities) { city in
                    HStack {
                        Text(city.name)
                        Button("Remove") { clock.remove(city) }
                    }
                }
            }
        }
        LabeledContent("Add a city") {
            TextField("", text: $text, prompt: Text(clock.isFull ? "Remove one first" : "Name"))
                .frame(width: 180)
                .disabled(clock.isFull)
        }
        ForEach(matches) { city in
            HStack {
                Text(city.name)
                Text(city.zone).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Add") {
                    clock.add(city)
                    text = ""
                }
            }
        }
    }

    private var matches: [WorldCity] {
        guard !clock.isFull else { return [] }
        return WorldClock.search(text).filter { !clock.cities.contains($0) }
    }
}
