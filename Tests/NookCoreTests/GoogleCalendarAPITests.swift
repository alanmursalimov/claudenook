import XCTest
@testable import NookCore

final class GoogleCalendarAPITests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func query(_ url: URL) -> [String: String] {
        var result: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            result[item.name] = item.value
        }
        return result
    }

    private func form(_ data: Data) -> [String: String] {
        query(URL(string: "http://x/?" + String(decoding: data, as: UTF8.self))!)
    }

    // MARK: PKCE

    func testVerifierUsesUnreservedAlphabet() {
        let verifier = GoogleCalendarAPI.randomString(length: 64)
        XCTAssertEqual(verifier.count, 64)
        let allowed = Set(GoogleCalendarAPI.unreserved)
        XCTAssertTrue(verifier.allSatisfy { allowed.contains($0) })
        XCTAssertNotEqual(verifier, GoogleCalendarAPI.randomString(length: 64))
    }

    func testBase64URLMatchesRFC7636Example() {
        // SHA-256 of "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk" (RFC 7636, appendix B).
        let digest = Data([19, 211, 30, 150, 26, 26, 216, 236, 47, 22, 177, 12, 76, 152, 46, 8, 118, 168, 120, 173,
                           109, 241, 68, 86, 110, 225, 137, 74, 203, 112, 249, 195])
        XCTAssertEqual(GoogleCalendarAPI.base64URL(digest), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(GoogleCalendarAPI.base64URL(Data([0xFB, 0xFF])), "-_8")
    }

    // MARK: OAuth requests

    func testAuthURL() {
        let url = GoogleCalendarAPI.authURL(clientID: "123-abc.apps.googleusercontent.com",
                                            redirectURI: GoogleCalendarAPI.redirectURI(port: 51234),
                                            codeChallenge: "chal-lenge_", state: "st~ate")
        XCTAssertTrue(url.absoluteString.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"))
        XCTAssertTrue(url.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A51234"))
        let items = query(url)
        XCTAssertEqual(items["client_id"], "123-abc.apps.googleusercontent.com")
        XCTAssertEqual(items["redirect_uri"], "http://127.0.0.1:51234")
        XCTAssertEqual(items["response_type"], "code")
        XCTAssertEqual(items["scope"], "https://www.googleapis.com/auth/calendar.readonly")
        XCTAssertEqual(items["code_challenge"], "chal-lenge_")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["access_type"], "offline")
        XCTAssertEqual(items["prompt"], "consent")
        XCTAssertEqual(items["state"], "st~ate")
    }

    func testTokenBodies() {
        let body = GoogleCalendarAPI.authorizationCodeBody(code: "4/0Ab+c d", clientID: "id", clientSecret: "GOCSPX-s&x",
                                                           redirectURI: "http://127.0.0.1:9", codeVerifier: "v")
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("code=4%2F0Ab%2Bc%20d"))
        XCTAssertTrue(text.contains("client_secret=GOCSPX-s%26x"))
        XCTAssertEqual(form(body), ["code": "4/0Ab+c d", "client_id": "id", "client_secret": "GOCSPX-s&x",
                                    "redirect_uri": "http://127.0.0.1:9", "grant_type": "authorization_code",
                                    "code_verifier": "v"])
        let refresh = GoogleCalendarAPI.refreshBody(refreshToken: "1//r", clientID: "id", clientSecret: "s")
        XCTAssertEqual(form(refresh), ["refresh_token": "1//r", "client_id": "id", "client_secret": "s",
                                       "grant_type": "refresh_token"])
    }

    func testDecodeToken() {
        let ok = GoogleCalendarAPI.decodeToken(Data("""
        {"access_token":"ya29.a","expires_in":3599,"refresh_token":"1//r","scope":"x","token_type":"Bearer"}
        """.utf8))
        XCTAssertEqual(ok, .init(accessToken: "ya29.a", expiresIn: 3599, refreshToken: "1//r"))
        XCTAssertNil(ok?.errorMessage)

        let refreshed = GoogleCalendarAPI.decodeToken(Data(#"{"access_token":"ya29.b","expires_in":3599}"#.utf8))
        XCTAssertNil(refreshed?.refreshToken)
        XCTAssertEqual(refreshed?.expiresIn, 3599)

        let failed = GoogleCalendarAPI.decodeToken(Data(#"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#.utf8))
        XCTAssertEqual(failed?.error, "invalid_grant")
        XCTAssertEqual(failed?.errorMessage, "Token has been expired or revoked. (invalid_grant)")
        XCTAssertEqual(GoogleCalendarAPI.decodeToken(Data(#"{"error":"invalid_client"}"#.utf8))?.errorMessage, "invalid_client")

        XCTAssertNil(GoogleCalendarAPI.decodeToken(Data("<html>".utf8)))
        XCTAssertNil(GoogleCalendarAPI.decodeToken(Data("{}".utf8)))
    }

    func testAPIErrorMessage() {
        let data = Data(#"{"error":{"code":403,"message":"Google Calendar API has not been used in project 1 before or it is disabled."}}"#.utf8)
        XCTAssertEqual(GoogleCalendarAPI.apiErrorMessage(data), "Google Calendar API has not been used in project 1 before or it is disabled.")
        XCTAssertNil(GoogleCalendarAPI.apiErrorMessage(Data("nope".utf8)))
    }

    // MARK: Loopback redirect

    func testParseCallback() {
        XCTAssertEqual(GoogleCalendarAPI.parseCallback(path: "/?state=abc&code=4%2F0AbC&scope=x", expectedState: "abc"),
                       .code("4/0AbC"))
        XCTAssertEqual(GoogleCalendarAPI.parseCallback(path: "/favicon.ico", expectedState: "abc"), .ignore)
        XCTAssertEqual(GoogleCalendarAPI.parseCallback(path: "/", expectedState: "abc"), .ignore)
        guard case .failure = GoogleCalendarAPI.parseCallback(path: "/?state=evil&code=x", expectedState: "abc") else {
            return XCTFail("state must match")
        }
        XCTAssertEqual(GoogleCalendarAPI.parseCallback(path: "/?error=access_denied&state=abc", expectedState: "abc"),
                       .failure("Google sign-in was cancelled."))
        guard case .failure = GoogleCalendarAPI.parseCallback(path: "/?state=abc", expectedState: "abc") else {
            return XCTFail("missing code")
        }
    }

    func testRedirectRequestParses() {
        let raw = "GET /?state=s&code=c HTTP/1.1\r\nHost: 127.0.0.1:5000\r\nUser-Agent: x\r\n\r\n"
        guard case .complete(let request) = HTTPRequest.parse(Data(raw.utf8)) else { return XCTFail() }
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(GoogleCalendarAPI.parseCallback(path: request.path, expectedState: "s"), .code("c"))
    }

    func testCallbackPageEscapes() {
        let page = String(decoding: GoogleCalendarAPI.callbackPage(success: false, message: "<script>x</script>"), as: UTF8.self)
        XCTAssertTrue(page.hasPrefix("HTTP/1.1 200 OK\r\nContent-Type: text/html"))
        XCTAssertFalse(page.contains("<script>"))
        XCTAssertTrue(page.contains("&lt;script&gt;x&lt;/script&gt;"))
        let parts = page.components(separatedBy: "\r\n\r\n")
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts[0].contains("Content-Length: \(parts[1].utf8.count)"))
    }

    // MARK: Calendar API

    func testDecodeCalendarList() {
        let data = Data("""
        {"kind":"calendar#calendarList","items":[
          {"id":"me@gmail.com","summary":"me@gmail.com","backgroundColor":"#9fe1e7","selected":true,"primary":true},
          {"id":"de.swiss#holiday@group.v.calendar.google.com","summary":"Holidays","summaryOverride":"Feiertage","backgroundColor":"#16a765"},
          {"id":"work","summary":"Work","backgroundColor":"#ff7537","selected":true,"hidden":true},
          {"summary":"broken"}
        ]}
        """.utf8)
        let list = GoogleCalendarAPI.decodeCalendarList(data)
        XCTAssertEqual(list?.count, 3)
        XCTAssertEqual(list?[0], .init(id: "me@gmail.com", summary: "me@gmail.com", backgroundColor: "#9fe1e7",
                                       selected: true, primary: true))
        XCTAssertEqual(list?[1].summary, "Feiertage")
        XCTAssertEqual(list?.map(\.isVisible), [true, false, false])
        XCTAssertNil(GoogleCalendarAPI.decodeCalendarList(Data("{}".utf8)))
    }

    func testEventsURL() {
        let start = Date(timeIntervalSince1970: 1_797_552_000) // 2026-12-18T00:00:00Z
        let url = GoogleCalendarAPI.eventsURL(calendarID: "de.swiss#holiday@group.v.calendar.google.com",
                                              timeMin: start, timeMax: start + 7 * 86_400)
        XCTAssertTrue(url.absoluteString.hasPrefix(
            "https://www.googleapis.com/calendar/v3/calendars/de.swiss%23holiday%40group.v.calendar.google.com/events?"))
        let items = query(url)
        XCTAssertEqual(items["timeMin"], "2026-12-18T00:00:00Z")
        XCTAssertEqual(items["timeMax"], "2026-12-25T00:00:00Z")
        XCTAssertEqual(items["singleEvents"], "true")
        XCTAssertEqual(items["orderBy"], "startTime")
        XCTAssertEqual(items["maxResults"], "50")
    }

    func testDecodeEvents() {
        let data = Data("""
        {"items":[
          {"id":"a","status":"confirmed","summary":"Standup","htmlLink":"https://www.google.com/calendar/event?eid=YQ",
           "start":{"dateTime":"2026-12-18T09:30:00+01:00"},"end":{"dateTime":"2026-12-18T09:45:00.500+01:00"}},
          {"id":"b","summary":"Holiday","start":{"date":"2026-12-24"},"end":{"date":"2026-12-26"}},
          {"id":"c","status":"cancelled"},
          {"id":"d","status":"cancelled","summary":"Gone","start":{"dateTime":"2026-12-18T10:00:00Z"},"end":{"dateTime":"2026-12-18T11:00:00Z"}},
          {"id":"e","start":{"dateTime":"2026-12-18T12:00:00Z"},"end":{"dateTime":"2026-12-18T13:00:00Z"},
           "attendees":[{"email":"me@x","self":true,"responseStatus":"declined"}]},
          {"id":"f","summary":"","start":{"dateTime":"2026-12-18T14:00:00Z"},"end":{"dateTime":"2026-12-18T15:00:00Z"},
           "attendees":[{"email":"me@x","self":true,"responseStatus":"accepted"}]}
        ]}
        """.utf8)
        guard let events = GoogleCalendarAPI.decodeEvents(data, calendar: utc) else { return XCTFail() }
        XCTAssertEqual(events.map(\.id), ["a", "b", "f"])
        XCTAssertEqual(events[0].title, "Standup")
        XCTAssertEqual(events[0].start, Date(timeIntervalSince1970: 1_797_582_600)) // 08:30Z
        XCTAssertEqual(events[0].end.timeIntervalSince(events[0].start), 15 * 60 + 0.5, accuracy: 0.01)
        XCTAssertFalse(events[0].allDay)
        XCTAssertEqual(events[0].htmlLink, "https://www.google.com/calendar/event?eid=YQ")
        XCTAssertTrue(events[1].allDay)
        XCTAssertEqual(events[1].start, Date(timeIntervalSince1970: 1_798_070_400)) // 2026-12-24T00:00Z
        XCTAssertEqual(events[1].end.timeIntervalSince(events[1].start), 2 * 86_400)
        XCTAssertEqual(events[2].title, "(No title)")
    }

    // MARK: Dates and colours

    func testParseDateTime() {
        XCTAssertEqual(GoogleCalendarAPI.parseDateTime("2026-12-18T00:00:00Z"), Date(timeIntervalSince1970: 1_797_552_000))
        XCTAssertEqual(GoogleCalendarAPI.parseDateTime("2026-12-17T19:00:00-05:00"), Date(timeIntervalSince1970: 1_797_552_000))
        XCTAssertEqual(GoogleCalendarAPI.parseDateTime("2026-12-18T00:00:00.250Z")!.timeIntervalSince1970,
                       1_797_552_000.25, accuracy: 0.001)
        XCTAssertNil(GoogleCalendarAPI.parseDateTime("2026-12-18"))
        XCTAssertNil(GoogleCalendarAPI.parseDateTime("soon"))
    }

    func testParseDate() {
        XCTAssertEqual(GoogleCalendarAPI.parseDate("2026-12-18", calendar: utc), Date(timeIntervalSince1970: 1_797_552_000))
        var zurich = Calendar(identifier: .gregorian)
        zurich.timeZone = TimeZone(identifier: "Europe/Zurich")!
        XCTAssertEqual(GoogleCalendarAPI.parseDate("2026-12-18", calendar: zurich), Date(timeIntervalSince1970: 1_797_548_400))
        XCTAssertNil(GoogleCalendarAPI.parseDate("2026-02-30", calendar: utc))
        XCTAssertNil(GoogleCalendarAPI.parseDate("2026-13-01", calendar: utc))
        XCTAssertNil(GoogleCalendarAPI.parseDate("18.12.2026", calendar: utc))
    }

    func testHexColor() {
        let teal = GoogleCalendarAPI.rgb(hex: "#9fe1e7")
        XCTAssertEqual(teal?.red ?? 0, 159.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(teal?.green ?? 0, 225.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(teal?.blue ?? 0, 231.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(GoogleCalendarAPI.rgb(hex: "FFFFFF")?.red, 1)
        XCTAssertEqual(GoogleCalendarAPI.rgb(hex: "#f00")?.red, 1)
        XCTAssertEqual(GoogleCalendarAPI.rgb(hex: "#f00")?.green, 0)
        XCTAssertNil(GoogleCalendarAPI.rgb(hex: "#12345"))
        XCTAssertNil(GoogleCalendarAPI.rgb(hex: "#zzzzzz"))
    }
}
