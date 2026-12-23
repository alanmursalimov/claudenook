import Foundation

/// A city on the world clock.
public struct WorldCity: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    /// IANA time zone, like "Asia/Tokyo".
    public var zone: String
    public var id: String { zone + "|" + name }

    public init(name: String, zone: String) {
        self.name = name
        self.zone = zone
    }
}

public enum WorldClock {
    /// Shown until the user picks their own: three big cities outside the local time zone.
    public static func defaults(local: String) -> [WorldCity] {
        let cities = [
            WorldCity(name: "New York", zone: "America/New_York"),
            WorldCity(name: "London", zone: "Europe/London"),
            WorldCity(name: "Tokyo", zone: "Asia/Tokyo"),
            WorldCity(name: "San Francisco", zone: "America/Los_Angeles"),
        ]
        return Array(cities.filter { $0.zone != local }.prefix(3))
    }

    /// Big cities the time zone list doesn't name.
    private static let extraCities: [(name: String, zone: String)] = [
        ("San Francisco", "America/Los_Angeles"), ("Seattle", "America/Los_Angeles"), ("San Diego", "America/Los_Angeles"),
        ("Las Vegas", "America/Los_Angeles"), ("Austin", "America/Chicago"), ("Dallas", "America/Chicago"),
        ("Houston", "America/Chicago"), ("Boston", "America/New_York"), ("Washington", "America/New_York"),
        ("Miami", "America/New_York"), ("Atlanta", "America/New_York"), ("Montreal", "America/Toronto"),
        ("Rio de Janeiro", "America/Sao_Paulo"), ("Geneva", "Europe/Zurich"), ("Bern", "Europe/Zurich"),
        ("Basel", "Europe/Zurich"), ("Munich", "Europe/Berlin"), ("Hamburg", "Europe/Berlin"),
        ("Frankfurt", "Europe/Berlin"), ("Cologne", "Europe/Berlin"), ("Milan", "Europe/Rome"),
        ("Barcelona", "Europe/Madrid"), ("Lyon", "Europe/Paris"), ("Edinburgh", "Europe/London"),
        ("Manchester", "Europe/London"), ("Saint Petersburg", "Europe/Moscow"), ("Kyiv", "Europe/Kiev"),
        ("Ankara", "Europe/Istanbul"), ("Abu Dhabi", "Asia/Dubai"), ("Delhi", "Asia/Kolkata"),
        ("Mumbai", "Asia/Kolkata"), ("Bangalore", "Asia/Kolkata"), ("Beijing", "Asia/Shanghai"),
        ("Shenzhen", "Asia/Shanghai"), ("Osaka", "Asia/Tokyo"), ("Hanoi", "Asia/Ho_Chi_Minh"),
        ("Cape Town", "Africa/Johannesburg"), ("Canberra", "Australia/Sydney"),
    ]

    private static let allCities: [WorldCity] = {
        let known = TimeZone.knownTimeZoneIdentifiers.compactMap { zone -> WorldCity? in
            guard zone.contains("/"), !zone.hasPrefix("Etc/"), let last = zone.split(separator: "/").last else { return nil }
            return WorldCity(name: last.replacingOccurrences(of: "_", with: " "), zone: zone)
        }
        let extra = extraCities.map { WorldCity(name: $0.name, zone: $0.zone) }
        return Set(known + defaults(local: "") + extra).sorted { ($0.name, $0.zone) < ($1.name, $1.zone) }
    }()

    /// Cities whose name (or a word of it) starts with the text; full-name matches come first.
    public static func search(_ text: String, limit: Int = 5) -> [WorldCity] {
        let query = folded(text)
        guard !query.isEmpty else { return [] }
        let names = allCities.map { (city: $0, name: folded($0.name)) }
        let first = names.filter { $0.name.hasPrefix(query) }
        let later = names.filter { !$0.name.hasPrefix(query) && $0.name.contains(" " + query) }
        return (first + later).prefix(limit).map { $0.city }
    }

    private static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
    }

    /// "+9 h", "−3:30 h" or "Same time", seen from the local time zone.
    public static func offsetText(from local: TimeZone, to other: TimeZone, at date: Date) -> String {
        let minutes = (other.secondsFromGMT(for: date) - local.secondsFromGMT(for: date)) / 60
        guard minutes != 0 else { return "Same time" }
        let sign = minutes > 0 ? "+" : "−"
        let (hours, rest) = (abs(minutes) / 60, abs(minutes) % 60)
        return rest == 0 ? "\(sign)\(hours) h" : "\(sign)\(hours):" + String(format: "%02d h", rest)
    }

    /// "Tomorrow" or "Yesterday" when the other place has a different date, else nil.
    public static func dayText(from local: TimeZone, to other: TimeZone, at date: Date) -> String? {
        func day(_ zone: TimeZone) -> Int {
            Int(((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86_400).rounded(.down))
        }
        let difference = day(other) - day(local)
        if difference == 0 { return nil }
        return difference > 0 ? "Tomorrow" : "Yesterday"
    }
}
