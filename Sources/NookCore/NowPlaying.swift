import Foundation

/// The players the Box can show and control.
public enum MusicPlayer: String, CaseIterable, Sendable {
    case spotify, appleMusic

    public var bundleID: String {
        switch self {
        case .spotify: return "com.spotify.client"
        case .appleMusic: return "com.apple.Music"
        }
    }

    public var name: String {
        switch self {
        case .spotify: return "Spotify"
        case .appleMusic: return "Music"
        }
    }

    /// The distributed notification the player posts when the track or its state changes.
    public var notification: String {
        switch self {
        case .spotify: return "com.spotify.client.PlaybackStateChanged"
        case .appleMusic: return "com.apple.Music.playerInfo"
        }
    }
}

/// The track a player has loaded, playing or paused. Times are in seconds.
public struct NowPlaying: Equatable, Sendable {
    public var player: MusicPlayer
    public var title: String
    public var artist: String
    public var album: String
    /// 0 when unknown (radio streams).
    public var duration: Double
    /// Nil when the source didn't say.
    public var position: Double?
    public var isPlaying: Bool
    public var artworkURL: URL?

    public init(player: MusicPlayer, title: String, artist: String = "", album: String = "", duration: Double = 0,
                position: Double? = nil, isPlaying: Bool, artworkURL: URL? = nil) {
        self.player = player
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        self.isPlaying = isPlaying
        self.artworkURL = artworkURL
    }

    /// The same song, whatever its position. The players' own ids differ between scripts and notifications.
    public func isSameTrack(as other: NowPlaying) -> Bool {
        player == other.player && title == other.title && artist == other.artist && album == other.album
    }

    /// Where the track is `seconds` after it was read, never past its end.
    public func position(after seconds: Double) -> Double {
        let moved = max(0, (position ?? 0) + (isPlaying ? max(0, seconds) : 0))
        return duration > 0 ? min(duration, moved) : moved
    }

    /// "3:07", or "1:02:07" for long ones.
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0, seconds < 1_000_000 else { return "0:00" }
        let total = Int(seconds)
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// Which of the loaded tracks to show: a playing one first, then the player shown last.
    public static func pick(_ tracks: [NowPlaying], last: MusicPlayer?) -> NowPlaying? {
        let playing = tracks.filter(\.isPlaying)
        let candidates = playing.isEmpty ? tracks : playing
        return candidates.first { $0.player == last } ?? candidates.first
    }
}

/// Reads what the players' scripts and notifications say.
public enum NowPlayingParser {
    /// The script's answer: state, title, artist, album, duration, position, artwork address.
    /// Nil when nothing is loaded.
    public static func track(player: MusicPlayer, fields: [String?]) -> NowPlaying? {
        func field(_ index: Int) -> String? { index < fields.count ? text(fields[index]) : nil }
        guard let state = field(0)?.lowercased(), state != "stopped", let title = field(1) else { return nil }
        // Spotify counts the length in milliseconds, Music in seconds.
        let length = field(4).flatMap(number) ?? 0
        return NowPlaying(player: player, title: title, artist: field(2) ?? "", album: field(3) ?? "",
                          duration: player == .spotify ? length / 1000 : length,
                          position: field(5).flatMap(number),
                          isPlaying: state == "playing",
                          artworkURL: field(6).flatMap(artworkURL))
    }

    /// What a player's notification says. Nil when it stopped.
    public static func track(player: MusicPlayer, userInfo: [AnyHashable: Any]) -> NowPlaying? {
        guard let state = (userInfo["Player State"] as? String)?.lowercased(), state != "stopped",
              let title = text(userInfo["Name"] as? String) else { return nil }
        // Both give the length in milliseconds here.
        let length = anyNumber(userInfo[player == .spotify ? "Duration" : "Total Time"]) ?? 0
        return NowPlaying(player: player, title: title,
                          artist: text(userInfo["Artist"] as? String) ?? "",
                          album: text(userInfo["Album"] as? String) ?? "",
                          duration: length / 1000,
                          position: anyNumber(userInfo["Playback Position"]),
                          isPlaying: state == "playing")
    }

    /// Nil for an empty text and for AppleScript's "missing value".
    static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed != "missing value" else { return nil }
        return trimmed
    }

    /// Reads "215.4" as well as "215,4": scripts write numbers the way the Mac's region does.
    static func number(_ value: String) -> Double? {
        var digits = value.filter { !$0.isWhitespace }
        if let comma = digits.lastIndex(of: ",") {
            if let point = digits.lastIndex(of: "."), point > comma {
                digits.removeAll { $0 == "," }
            } else {
                digits.removeAll { $0 == "." }
                digits = digits.replacingOccurrences(of: ",", with: ".")
            }
        }
        guard let number = Double(digits), number.isFinite else { return nil }
        return number
    }

    private static func anyNumber(_ value: Any?) -> Double? {
        if let value = value as? Double { return value.isFinite ? value : nil }
        if let value = value as? Int { return Double(value) }
        if let value = value as? String { return number(value) }
        return nil
    }

    /// Only https; Spotify's old http addresses work with https too.
    static func artworkURL(_ value: String) -> URL? {
        guard var parts = URLComponents(string: value), let host = parts.host, !host.isEmpty else { return nil }
        if parts.scheme == "http" { parts.scheme = "https" }
        return parts.scheme == "https" ? parts.url : nil
    }
}
