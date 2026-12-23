import Foundation

/// A city the user picked for the weather card.
public struct WeatherPlace: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// "Zurich, Switzerland": tells apart places with the same name.
    public var region: String
    public var latitude: Double
    public var longitude: Double

    public init(name: String, region: String, latitude: Double, longitude: Double) {
        self.name = name
        self.region = region
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// The current weather and the next hours. Temperatures are in °C.
public struct WeatherReport: Equatable, Sendable {
    public struct Hour: Equatable, Identifiable, Sendable {
        public var date: Date
        public var temperature: Double
        public var code: Int
        public var isDay: Bool
        public var id: Date { date }

        public init(date: Date, temperature: Double, code: Int, isDay: Bool) {
            self.date = date
            self.temperature = temperature
            self.code = code
            self.isDay = isDay
        }
    }

    public var temperature: Double
    /// WMO weather code.
    public var code: Int
    public var isDay: Bool
    public var high: Double?
    public var low: Double?
    public var hours: [Hour]
    /// The city's distance from GMT, for the hour labels.
    public var utcOffset: Int

    public init(temperature: Double, code: Int, isDay: Bool, high: Double?, low: Double?, hours: [Hour], utcOffset: Int) {
        self.temperature = temperature
        self.code = code
        self.isDay = isDay
        self.high = high
        self.low = low
        self.hours = hours
        self.utcOffset = utcOffset
    }

    public func upcoming(after now: Date, count: Int) -> [Hour] {
        Array(hours.filter { $0.date > now }.prefix(max(0, count)))
    }
}

/// Open-Meteo: free, no key, no account.
public enum WeatherAPI {
    public static func searchURL(city: String, language: String) -> URL? {
        var parts = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        parts?.queryItems = [
            URLQueryItem(name: "name", value: city),
            URLQueryItem(name: "count", value: "5"),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "format", value: "json"),
        ]
        return parts?.url
    }

    public static func forecastURL(for place: WeatherPlace) -> URL? {
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        parts?.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", place.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "forecast_days", value: "2"),
        ]
        return parts?.url
    }

    private struct SearchAnswer: Decodable {
        struct Place: Decodable {
            let name: String
            let latitude: Double
            let longitude: Double
            let country: String?
            let admin1: String?
        }
        /// Missing when nothing matches.
        let results: [Place]?
    }

    /// Nil when the answer can't be read; empty when no city matches.
    public static func places(from data: Data) -> [WeatherPlace]? {
        guard let answer = try? JSONDecoder().decode(SearchAnswer.self, from: data) else { return nil }
        return (answer.results ?? []).map { place in
            let region = [place.admin1, place.country].compactMap { $0 }.filter { !$0.isEmpty && $0 != place.name }
            return WeatherPlace(name: place.name, region: region.joined(separator: ", "),
                                latitude: place.latitude, longitude: place.longitude)
        }
    }

    private struct ForecastAnswer: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int?
            let is_day: Int?
        }
        struct Hourly: Decodable {
            let time: [Int]
            let temperature_2m: [Double?]
            let weather_code: [Int?]?
            let is_day: [Int?]?
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double?]?
            let temperature_2m_min: [Double?]?
        }
        let utc_offset_seconds: Int?
        let current: Current
        let hourly: Hourly?
        let daily: Daily?
    }

    public static func report(from data: Data) -> WeatherReport? {
        guard let answer = try? JSONDecoder().decode(ForecastAnswer.self, from: data) else { return nil }
        var hours: [WeatherReport.Hour] = []
        if let hourly = answer.hourly {
            for (index, time) in hourly.time.enumerated() {
                guard index < hourly.temperature_2m.count, let temperature = hourly.temperature_2m[index] else { continue }
                let code = value(hourly.weather_code, at: index) ?? 3
                let isDay = (value(hourly.is_day, at: index) ?? 1) != 0
                hours.append(WeatherReport.Hour(date: Date(timeIntervalSince1970: TimeInterval(time)),
                                                temperature: temperature, code: code, isDay: isDay))
            }
        }
        return WeatherReport(temperature: answer.current.temperature_2m,
                             code: answer.current.weather_code ?? 3,
                             isDay: (answer.current.is_day ?? 1) != 0,
                             high: value(answer.daily?.temperature_2m_max, at: 0),
                             low: value(answer.daily?.temperature_2m_min, at: 0),
                             hours: hours,
                             utcOffset: answer.utc_offset_seconds ?? 0)
    }

    private static func value<T>(_ list: [T?]?, at index: Int) -> T? {
        guard let list, index < list.count else { return nil }
        return list[index]
    }
}

/// Words, symbols and units for the weather.
public enum WeatherText {
    /// WMO weather code to a short English description.
    public static func condition(_ code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly clear"
        case 2: return "Partly cloudy"
        case 3: return "Cloudy"
        case 45, 48: return "Fog"
        case 51, 53, 55: return "Drizzle"
        case 56, 57, 66, 67: return "Freezing rain"
        case 61: return "Light rain"
        case 63: return "Rain"
        case 65: return "Heavy rain"
        case 71, 73, 75, 77: return "Snow"
        case 80, 81, 82: return "Showers"
        case 85, 86: return "Snow showers"
        case 95, 96, 99: return "Thunderstorm"
        default: return "Cloudy"
        }
    }

    /// SF Symbol for a WMO weather code.
    public static func symbol(_ code: Int, isDay: Bool) -> String {
        switch code {
        case 0, 1: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51, 53, 55: return "cloud.drizzle.fill"
        case 56, 57, 66, 67: return "cloud.sleet.fill"
        case 61, 63: return "cloud.rain.fill"
        case 65: return "cloud.heavyrain.fill"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow.fill"
        case 80, 81, 82: return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 95, 96, 99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    /// `preference` is macOS's own temperature setting ("Celsius", "Fahrenheit" or nothing); else the region decides.
    public static func usesFahrenheit(region: String?, preference: String?) -> Bool {
        if let preference { return preference == "Fahrenheit" }
        let regions: Set<String> = ["US", "PR", "GU", "VI", "AS", "MP", "UM", "BS", "BZ", "KY", "PW", "FM", "MH", "LR"]
        return regions.contains(region ?? "")
    }

    /// "21°", rounded, without a "-0°".
    public static func temperature(_ celsius: Double, fahrenheit: Bool) -> String {
        let value = fahrenheit ? celsius * 9 / 5 + 32 : celsius
        guard value.isFinite, abs(value) < 1000 else { return "–" }
        return "\(Int(value.rounded()))°"
    }
}
