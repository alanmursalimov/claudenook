import XCTest
@testable import NookCore

final class WidgetDataTests: XCTestCase {
    // MARK: Music

    func testSpotifyScriptFields() throws {
        let track = try XCTUnwrap(NowPlayingParser.track(player: .spotify, fields: [
            "playing", "Song", "Band", "Album", "215000", "12,5", "http://i.scdn.co/image/abc",
        ]))
        XCTAssertTrue(track.isPlaying)
        XCTAssertEqual(track.duration, 215)
        XCTAssertEqual(track.position, 12.5)
        XCTAssertEqual(track.artworkURL?.absoluteString, "https://i.scdn.co/image/abc")
    }

    func testMusicScriptFieldsWithMissingValues() throws {
        let track = try XCTUnwrap(NowPlayingParser.track(player: .appleMusic, fields: [
            "paused", "Song", "missing value", nil, "187,25", "missing value",
        ]))
        XCTAssertFalse(track.isPlaying)
        XCTAssertEqual(track.artist, "")
        XCTAssertEqual(track.duration, 187.25)
        XCTAssertNil(track.position)
        XCTAssertNil(track.artworkURL)
        XCTAssertNil(NowPlayingParser.track(player: .appleMusic, fields: ["stopped"]))
        XCTAssertNil(NowPlayingParser.track(player: .appleMusic, fields: []))
    }

    func testNumbers() {
        XCTAssertEqual(NowPlayingParser.number("1,234.5"), 1234.5)
        XCTAssertEqual(NowPlayingParser.number("1.234,5"), 1234.5)
        XCTAssertEqual(NowPlayingParser.number("2,15E+5"), 215_000)
        XCTAssertNil(NowPlayingParser.number("abc"))
    }

    func testPlayerNotifications() throws {
        let spotify: [AnyHashable: Any] = ["Player State": "Playing", "Name": "Song", "Artist": "Band",
                                           "Duration": 200_000, "Playback Position": 3.5]
        let track = try XCTUnwrap(NowPlayingParser.track(player: .spotify, userInfo: spotify))
        XCTAssertEqual(track.duration, 200)
        XCTAssertEqual(track.position, 3.5)
        let music: [AnyHashable: Any] = ["Player State": "Paused", "Name": "Song", "Total Time": 90_000]
        XCTAssertEqual(NowPlayingParser.track(player: .appleMusic, userInfo: music)?.duration, 90)
        XCTAssertNil(NowPlayingParser.track(player: .appleMusic, userInfo: ["Player State": "Stopped"]))
    }

    func testPositionStopsAtTheEndAndWhilePaused() {
        var track = NowPlaying(player: .spotify, title: "Song", duration: 100, position: 90, isPlaying: true)
        XCTAssertEqual(track.position(after: 5), 95)
        XCTAssertEqual(track.position(after: 50), 100)
        track.isPlaying = false
        XCTAssertEqual(track.position(after: 5), 90)
        XCTAssertEqual(NowPlaying.clock(187.9), "3:07")
        XCTAssertEqual(NowPlaying.clock(3727), "1:02:07")
    }

    func testPickPrefersPlayingThenLastPlayer() {
        let paused = NowPlaying(player: .spotify, title: "A", isPlaying: false)
        let playing = NowPlaying(player: .appleMusic, title: "B", isPlaying: true)
        XCTAssertEqual(NowPlaying.pick([paused, playing], last: .spotify), playing)
        var alsoPaused = playing
        alsoPaused.isPlaying = false
        XCTAssertEqual(NowPlaying.pick([paused, alsoPaused], last: .appleMusic), alsoPaused)
        XCTAssertNil(NowPlaying.pick([], last: nil))
    }

    // MARK: Weather

    func testPlaces() throws {
        let json = #"{"results":[{"id":1,"name":"Bern","latitude":46.9,"longitude":7.4,"country":"Switzerland","admin1":"Bern"}]}"#
        let places = try XCTUnwrap(WeatherAPI.places(from: Data(json.utf8)))
        XCTAssertEqual(places, [WeatherPlace(name: "Bern", region: "Switzerland", latitude: 46.9, longitude: 7.4)])
        XCTAssertEqual(WeatherAPI.places(from: Data(#"{"generationtime_ms":0.5}"#.utf8)), [])
        XCTAssertNil(WeatherAPI.places(from: Data("oops".utf8)))
    }

    func testReport() throws {
        let json = """
        {"utc_offset_seconds":3600,
         "current":{"time":1000,"interval":900,"temperature_2m":-0.3,"weather_code":71,"is_day":0},
         "hourly":{"time":[0,3600,7200],"temperature_2m":[1.0,null,2.5],"weather_code":[0,1,61],"is_day":[0,1,1]},
         "daily":{"time":[0,86400],"temperature_2m_max":[4.5,6],"temperature_2m_min":[-2.1,0]}}
        """
        let report = try XCTUnwrap(WeatherAPI.report(from: Data(json.utf8)))
        XCTAssertEqual(report.code, 71)
        XCTAssertFalse(report.isDay)
        XCTAssertEqual(report.high, 4.5)
        XCTAssertEqual(report.low, -2.1)
        XCTAssertEqual(report.hours.count, 2)
        XCTAssertEqual(report.upcoming(after: Date(timeIntervalSince1970: 1000), count: 5).map(\.code), [61])
    }

    func testTemperatures() {
        XCTAssertEqual(WeatherText.temperature(-0.3, fahrenheit: false), "0°")
        XCTAssertEqual(WeatherText.temperature(20, fahrenheit: true), "68°")
        XCTAssertTrue(WeatherText.usesFahrenheit(region: "US", preference: nil))
        XCTAssertFalse(WeatherText.usesFahrenheit(region: "US", preference: "Celsius"))
        XCTAssertFalse(WeatherText.usesFahrenheit(region: "CH", preference: nil))
    }

    // MARK: World clock

    func testOffsetsAndDays() throws {
        let local = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        let tokyo = try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3600))
        let west = try XCTUnwrap(TimeZone(secondsFromGMT: -(2 * 3600 + 1800)))
        let evening = Date(timeIntervalSince1970: 20 * 3600)
        XCTAssertEqual(WorldClock.offsetText(from: local, to: tokyo, at: evening), "+8 h")
        XCTAssertEqual(WorldClock.offsetText(from: local, to: west, at: evening), "−3:30 h")
        XCTAssertEqual(WorldClock.offsetText(from: local, to: local, at: evening), "Same time")
        XCTAssertEqual(WorldClock.dayText(from: local, to: tokyo, at: evening), "Tomorrow")
        XCTAssertEqual(WorldClock.dayText(from: tokyo, to: local, at: evening), "Yesterday")
        XCTAssertNil(WorldClock.dayText(from: local, to: west, at: evening))
    }

    func testCitySearch() {
        XCTAssertEqual(WorldClock.search("new yo").first, WorldCity(name: "New York", zone: "America/New_York"))
        XCTAssertEqual(WorldClock.search("Francisco").first?.zone, "America/Los_Angeles")
        XCTAssertEqual(WorldClock.search("  "), [])
        XCTAssertFalse(WorldClock.defaults(local: "Europe/London").contains { $0.name == "London" })
        XCTAssertEqual(WorldClock.defaults(local: "Europe/London").count, 3)
    }

    // MARK: Clipboard

    func testClipsStayShortAndUnique() {
        var history = ClipboardClips(limit: 2)
        history.add("one")
        history.add("  \n")
        history.add("two")
        history.add("one")
        XCTAssertEqual(history.clips.map(\.text), ["one", "two"])
        history.add("three")
        XCTAssertEqual(history.clips.map(\.text), ["three", "one"])
        XCTAssertEqual(Set(history.clips.map(\.id)).count, 2)
        history.clear()
        XCTAssertTrue(history.clips.isEmpty)
    }

    func testClipPreviewAndSkippedTypes() {
        var history = ClipboardClips()
        history.add("\n   \n  hello \t world\nmore")
        XCTAssertEqual(history.clips.first?.preview, "hello world")
        XCTAssertTrue(ClipboardClips.shouldSkip(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        XCTAssertFalse(ClipboardClips.shouldSkip(types: ["public.utf8-plain-text"]))
    }
}
