import Foundation

/// Pure helpers for "Sign in with Google" (installed-app OAuth with PKCE and a loopback redirect)
/// and the read-only Google Calendar API. No networking here; the app target does the requests.
public enum GoogleCalendarAPI {
    public static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let apiBase = "https://www.googleapis.com/calendar/v3"
    public static let scope = "https://www.googleapis.com/auth/calendar.readonly"
    public static let calendarListURL = URL(string: apiBase + "/users/me/calendarList?minAccessRole=reader&maxResults=100")!

    // MARK: PKCE

    /// RFC 3986 unreserved characters, the alphabet of a PKCE code verifier.
    public static let unreserved = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public static func randomString<G: RandomNumberGenerator>(length: Int = 64, using generator: inout G) -> String {
        String((0..<length).map { _ in unreserved.randomElement(using: &generator)! })
    }

    public static func randomString(length: Int = 64) -> String {
        var generator = SystemRandomNumberGenerator()
        return randomString(length: length, using: &generator)
    }

    /// Base64url without padding (RFC 4648 §5), used for the S256 code challenge.
    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: Encoding

    private static let unreservedSet = CharacterSet(charactersIn: String(unreserved))

    public static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreservedSet) ?? value
    }

    /// `a=1&b=2`, every key and value percent-encoded.
    public static func formEncode(_ pairs: [(String, String)]) -> String {
        pairs.map { percentEncode($0.0) + "=" + percentEncode($0.1) }.joined(separator: "&")
    }

    public static func redirectURI(port: UInt16) -> String {
        "http://127.0.0.1:\(port)"
    }

    // MARK: OAuth

    public static func authURL(clientID: String, redirectURI: String, codeChallenge: String, state: String) -> URL {
        let query = formEncode([
            ("client_id", clientID),
            ("redirect_uri", redirectURI),
            ("response_type", "code"),
            ("scope", scope),
            ("code_challenge", codeChallenge),
            ("code_challenge_method", "S256"),
            ("access_type", "offline"),
            ("prompt", "consent"),
            ("state", state),
        ])
        return URL(string: authEndpoint + "?" + query)!
    }

    public static func authorizationCodeBody(code: String, clientID: String, clientSecret: String,
                                             redirectURI: String, codeVerifier: String) -> Data {
        Data(formEncode([
            ("code", code),
            ("client_id", clientID),
            ("client_secret", clientSecret),
            ("redirect_uri", redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", codeVerifier),
        ]).utf8)
    }

    public static func refreshBody(refreshToken: String, clientID: String, clientSecret: String) -> Data {
        Data(formEncode([
            ("client_id", clientID),
            ("client_secret", clientSecret),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ]).utf8)
    }

    public struct TokenResponse: Equatable, Sendable {
        public var accessToken: String?
        public var expiresIn: Int?
        public var refreshToken: String?
        public var error: String?
        public var errorDescription: String?

        public init(accessToken: String? = nil, expiresIn: Int? = nil, refreshToken: String? = nil,
                    error: String? = nil, errorDescription: String? = nil) {
            self.accessToken = accessToken
            self.expiresIn = expiresIn
            self.refreshToken = refreshToken
            self.error = error
            self.errorDescription = errorDescription
        }

        /// A readable message for a failed token request, nil when it worked.
        public var errorMessage: String? {
            if let error {
                if let errorDescription, !errorDescription.isEmpty { return "\(errorDescription) (\(error))" }
                return error
            }
            return accessToken == nil ? "Google sent no access token" : nil
        }
    }

    public static func decodeToken(_ data: Data) -> TokenResponse? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var response = TokenResponse()
        response.accessToken = object["access_token"] as? String
        response.refreshToken = object["refresh_token"] as? String
        if let seconds = object["expires_in"] as? Int {
            response.expiresIn = seconds
        } else if let seconds = object["expires_in"] as? Double {
            response.expiresIn = Int(seconds)
        } else if let text = object["expires_in"] as? String {
            response.expiresIn = Int(text)
        }
        response.error = object["error"] as? String
        response.errorDescription = object["error_description"] as? String
        if response.accessToken == nil && response.error == nil && response.refreshToken == nil { return nil }
        return response
    }

    /// `{"error": {"message": …}}` from the Calendar API, e.g. "Google Calendar API has not been used in project …".
    public static func apiErrorMessage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = object["error"] as? [String: Any] { return error["message"] as? String }
        if let error = object["error"] as? String { return (object["error_description"] as? String) ?? error }
        return nil
    }

    // MARK: Loopback redirect

    public enum Callback: Equatable, Sendable {
        /// Not the redirect (favicon, empty request); answer 404 and keep listening.
        case ignore
        case code(String)
        case failure(String)
    }

    /// Reads the browser's redirect, `GET /?state=…&code=…` (or `…&error=access_denied`).
    public static func parseCallback(path: String, expectedState: String) -> Callback {
        guard let components = URLComponents(string: "http://127.0.0.1" + path),
              components.path.isEmpty || components.path == "/" else { return .ignore }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
        guard query["state"] != nil || query["code"] != nil || query["error"] != nil else { return .ignore }
        guard query["state"] == expectedState else { return .failure("The sign-in answer didn't match. Try again.") }
        if let error = query["error"] {
            return .failure(error == "access_denied" ? "Google sign-in was cancelled." : "Google said: \(error)")
        }
        guard let code = query["code"], !code.isEmpty else { return .failure("Google sent no sign-in code.") }
        return .code(code)
    }

    public static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// A complete HTTP response with a small Claude-coloured page for the browser tab.
    public static func callbackPage(success: Bool, message: String) -> Data {
        let title = success ? "ClaudeNook is connected" : "Sign-in didn't work"
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>ClaudeNook</title>
        <style>body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;\
        background:#1F1E1D;color:#F5F4ED;font:15px -apple-system,system-ui,sans-serif}\
        main{text-align:center;max-width:420px;padding:24px}h1{font:500 24px ui-serif,Georgia,serif;margin:0 0 8px}\
        .dot{width:14px;height:14px;border-radius:7px;background:\(success ? "#D97757" : "#B5573A");margin:0 auto 18px}\
        p{color:rgba(245,244,237,.6);line-height:1.45}</style></head>
        <body><main><div class="dot"></div><h1>\(htmlEscape(title))</h1><p>\(htmlEscape(message))</p></main></body></html>
        """
        let body = Data(html.utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    // MARK: Calendar API

    public struct CalendarEntry: Equatable, Sendable {
        public var id: String
        public var summary: String
        public var backgroundColor: String?
        public var selected: Bool
        public var hidden: Bool
        public var primary: Bool

        public init(id: String, summary: String, backgroundColor: String? = nil,
                    selected: Bool = false, hidden: Bool = false, primary: Bool = false) {
            self.id = id
            self.summary = summary
            self.backgroundColor = backgroundColor
            self.selected = selected
            self.hidden = hidden
            self.primary = primary
        }

        /// Shown in Google Calendar's own list (it ticks `selected`), primary always counts.
        public var isVisible: Bool { !hidden && (selected || primary) }
    }

    public static func decodeCalendarList(_ data: Data) -> [CalendarEntry]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["items"] as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let summary = (item["summaryOverride"] as? String) ?? (item["summary"] as? String) ?? id
            return CalendarEntry(id: id, summary: summary,
                                 backgroundColor: item["backgroundColor"] as? String,
                                 selected: item["selected"] as? Bool ?? false,
                                 hidden: item["hidden"] as? Bool ?? false,
                                 primary: item["primary"] as? Bool ?? false)
        }
    }

    public static func eventsURL(calendarID: String, timeMin: Date, timeMax: Date, maxResults: Int = 50) -> URL {
        let query = formEncode([
            ("timeMin", rfc3339(timeMin)),
            ("timeMax", rfc3339(timeMax)),
            ("singleEvents", "true"),
            ("orderBy", "startTime"),
            ("maxResults", String(maxResults)),
        ])
        return URL(string: apiBase + "/calendars/" + percentEncode(calendarID) + "/events?" + query)!
    }

    public struct Event: Equatable, Sendable {
        public var id: String
        public var title: String
        public var start: Date
        public var end: Date
        public var allDay: Bool
        public var htmlLink: String?

        public init(id: String, title: String, start: Date, end: Date, allDay: Bool, htmlLink: String? = nil) {
            self.id = id
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
            self.htmlLink = htmlLink
        }
    }

    /// Events of one calendar. Cancelled events and ones you declined are left out.
    /// All-day dates are midnight in `calendar`'s time zone; their end is exclusive, as Google sends it.
    public static func decodeEvents(_ data: Data, calendar: Calendar = .current) -> [Event]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["items"] as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            guard let id = item["id"] as? String,
                  (item["status"] as? String) != "cancelled",
                  let start = item["start"] as? [String: Any] else { return nil }
            if let attendees = item["attendees"] as? [[String: Any]],
               attendees.contains(where: { ($0["self"] as? Bool) == true && ($0["responseStatus"] as? String) == "declined" }) {
                return nil
            }
            let end = item["end"] as? [String: Any] ?? start
            let title = (item["summary"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "(No title)"
            let link = item["htmlLink"] as? String
            if let day = start["date"] as? String, let startDate = parseDate(day, calendar: calendar) {
                let endDate = (end["date"] as? String).flatMap { parseDate($0, calendar: calendar) }
                    ?? calendar.date(byAdding: .day, value: 1, to: startDate) ?? startDate
                return Event(id: id, title: title, start: startDate, end: max(endDate, startDate),
                             allDay: true, htmlLink: link)
            }
            guard let text = start["dateTime"] as? String, let startDate = parseDateTime(text) else { return nil }
            let endDate = (end["dateTime"] as? String).flatMap(parseDateTime) ?? startDate
            return Event(id: id, title: title, start: startDate, end: max(endDate, startDate),
                         allDay: false, htmlLink: link)
        }
    }

    // MARK: Dates and colours

    /// RFC 3339 with offset, with or without fractional seconds: `2026-12-18T09:30:00+01:00`, `…05.123Z`.
    public static func parseDateTime(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// `2026-12-18` → midnight of that day in `calendar`'s time zone.
    public static func parseDate(_ text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == day else { return nil }
        return date
    }

    /// UTC, as `timeMin`/`timeMax` want it.
    public static func rfc3339(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// `#9fe1e7` (or `9FE1E7`, `#abc`) → components in 0…1.
    public static func rgb(hex: String) -> (red: Double, green: Double, blue: Double)? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}
