import AppKit
import SwiftUI
import NookCore

/// What Spotify and Apple Music are playing, and buttons for them.
///
/// macOS keeps its own "now playing" to itself since 15.4, so this asks the players with AppleScript
/// and listens to the notifications they post. A player that isn't running is never asked: a script would launch it.
final class MusicModel: NSObject, ObservableObject {
    static let shared = MusicModel()

    @Published private(set) var current: NowPlaying?
    /// When `current` had its position.
    @Published private(set) var readAt = Date()
    @Published private(set) var artwork: NSImage?
    /// Players the user didn't let ClaudeNook control.
    @Published private(set) var refused: Set<MusicPlayer> = []

    /// Only one script runs at a time, and never on the main thread.
    private let scripts = DispatchQueue(label: "app.claudenook.music", qos: .userInitiated)
    private var users = 0
    private var timer: Timer?
    private var listening = false
    private var reading = false
    private var readAgain = false
    /// Bumped by every button: an answer from before the click is out of date.
    private var commands = 0
    /// The track `artwork` belongs to, or is being loaded for.
    private var artworkTrack: NowPlaying?

    private override init() { super.init() }

    /// The user has to allow control of the shown player (or of the only one running).
    var needsPermission: Bool {
        if let current { return refused.contains(current.player) }
        return !refused.isEmpty
    }

    // MARK: While on screen

    /// Reference-counted, like the other monitors.
    func start() {
        users += 1
        listen()
        guard timer == nil else { return }
        if let current, !Self.isRunning(current.player) { show(nil) }
        // Closing the panel stops a picture that was still on its way.
        if artwork == nil { artworkTrack = nil }
        refresh()
        // Notifications tell about new tracks; this catches seeking and players that quit.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    private func listen() {
        guard !listening else { return }
        listening = true
        for player in MusicPlayer.allCases {
            // Delivered right away: ClaudeNook is never the active app, and would get them late otherwise.
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(playerChanged(_:)), name: Notification.Name(player.notification),
                object: nil, suspensionBehavior: .deliverImmediately)
        }
    }

    @objc private func playerChanged(_ note: Notification) {
        guard let player = MusicPlayer.allCases.first(where: { $0.notification == note.name.rawValue }) else { return }
        if var track = NowPlayingParser.track(player: player, userInfo: note.userInfo ?? [:]) {
            if track.isPlaying || current == nil || current?.player == player {
                if let current, current.isSameTrack(as: track) {
                    track.artworkURL = current.artworkURL
                    if track.position == nil { track.position = positionNow(of: current) }
                }
                show(track)
            }
        } else if current?.player == player {
            show(nil)
        }
        guard users > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.refresh() }
    }

    private func positionNow(of track: NowPlaying) -> Double {
        track.position(after: Date().timeIntervalSince(readAt))
    }

    // MARK: Reading

    private static func isRunning(_ player: MusicPlayer) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).contains { !$0.isTerminated }
    }

    private func refresh() {
        guard users > 0 else { return }
        guard !reading else {
            readAgain = true
            return
        }
        let players = MusicPlayer.allCases.filter { Self.isRunning($0) }
        guard !players.isEmpty else {
            if !refused.isEmpty { refused = [] }
            show(nil)
            return
        }
        reading = true
        let asked = commands
        scripts.async { [weak self] in
            var answers: [(MusicPlayer, MusicScript.Answer)] = []
            for player in players { answers.append((player, MusicScript.read(player))) }
            let result = answers
            DispatchQueue.main.async { [weak self] in self?.finish(result, asked: asked) }
        }
    }

    private func finish(_ answers: [(MusicPlayer, MusicScript.Answer)], asked: Int) {
        reading = false
        let again = readAgain
        readAgain = false
        // A button was pressed meanwhile; it refreshes again in a moment.
        guard asked == commands else { return }
        var tracks: [NowPlaying] = []
        var nowRefused = Set<MusicPlayer>()
        // Without an answer, what the player's notifications said still stands.
        var unknown = Set<MusicPlayer>()
        for (player, answer) in answers {
            switch answer {
            case .track(let track): tracks.append(track)
            case .nothing: break
            case .refused:
                nowRefused.insert(player)
                unknown.insert(player)
            case .failed: unknown.insert(player)
            }
        }
        if refused != nowRefused { refused = nowRefused }
        if var kept = current, unknown.contains(kept.player) {
            kept.position = positionNow(of: kept)
            tracks.append(kept)
        }
        show(NowPlaying.pick(tracks, last: current?.player))
        if again { refresh() }
    }

    private func show(_ track: NowPlaying?) {
        readAt = Date()
        if current != track { current = track }
        loadArtwork()
    }

    // MARK: Buttons

    func playPause() {
        guard var track = current else { return }
        // Shown right away; the next answer corrects it if the player didn't follow.
        track.position = positionNow(of: track)
        track.isPlaying.toggle()
        show(track)
        send("playpause", to: track.player)
    }

    func next() {
        guard let track = current else { return }
        send("next track", to: track.player)
    }

    func previous() {
        guard let track = current else { return }
        send("previous track", to: track.player)
    }

    func openPlayer(_ player: MusicPlayer) {
        guard let url = InstalledApp.url(bundleID: player.bundleID) else { return }
        InstalledApp.open(url)
    }

    func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }

    private func send(_ command: String, to player: MusicPlayer) {
        guard Self.isRunning(player) else {
            refresh()
            return
        }
        commands += 1
        scripts.async { [weak self] in
            MusicScript.send(command, to: player)
            // The players need a moment before they report the new track.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.refresh() }
        }
    }

    // MARK: Artwork

    /// Loads the picture of a new track, only while the card is on screen.
    private func loadArtwork() {
        guard let track = current else {
            artworkTrack = nil
            if artwork != nil { artwork = nil }
            return
        }
        guard users > 0 else { return }
        if let loaded = artworkTrack, loaded.isSameTrack(as: track) { return }
        if artwork != nil { artwork = nil }
        artworkTrack = nil
        switch track.player {
        case .spotify:
            // Its notification has no address; the script that follows does.
            guard let url = track.artworkURL else { return }
            artworkTrack = track
            WidgetNetwork.load(url) { [weak self] data in self?.gotArtwork(data, for: track, triesLeft: 0) }
        case .appleMusic:
            guard !refused.contains(.appleMusic) else { return }
            artworkTrack = track
            loadMusicArtwork(for: track, triesLeft: 2)
        }
    }

    private func loadMusicArtwork(for track: NowPlaying, triesLeft: Int) {
        guard Self.isRunning(.appleMusic) else { return }
        scripts.async { [weak self] in
            let data = MusicScript.musicArtwork()
            DispatchQueue.main.async { [weak self] in self?.gotArtwork(data, for: track, triesLeft: triesLeft) }
        }
    }

    private func gotArtwork(_ data: Data?, for track: NowPlaying, triesLeft: Int) {
        guard let wanted = artworkTrack, wanted.isSameTrack(as: track) else { return }
        if let data, let image = NSImage(data: data) {
            artwork = image
        } else if triesLeft > 0 {
            // Music fetches the picture of a streamed song a little after the song starts.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.users > 0, let wanted = self.artworkTrack, wanted.isSameTrack(as: track) else { return }
                self.loadMusicArtwork(for: track, triesLeft: triesLeft - 1)
            }
        }
    }
}

/// The AppleScripts. Only call these from the model's script queue.
private enum MusicScript {
    enum Answer {
        case track(NowPlaying)
        case nothing
        case refused
        case failed
    }

    /// "Not allowed to send Apple events", from Privacy & Security > Automation.
    private static let notPermitted = -1743

    static func read(_ player: MusicPlayer) -> Answer {
        // Only Spotify knows an address for the picture.
        let address = player == .spotify ? """
            try
                set end of nookFields to artwork url of current track
            end try
            """ : ""
        let source = wrap(player, """
            if player state is stopped then return {"stopped"}
            set nookState to "playing"
            if player state is paused then set nookState to "paused"
            set nookFields to {nookState, name of current track, artist of current track}
            set nookFields to nookFields & {album of current track, duration of current track, player position}
            \(address)
            return nookFields
            """)
        switch run(source) {
        case .success(let result):
            guard result.numberOfItems > 0 else { return .nothing }
            let texts = (1...result.numberOfItems).map { text(result.atIndex($0)) }
            guard let track = NowPlayingParser.track(player: player, fields: texts) else { return .nothing }
            return .track(track)
        case .failure(let error):
            return error.code == notPermitted ? .refused : .failed
        }
    }

    static func send(_ command: String, to player: MusicPlayer) {
        _ = run(wrap(player, command))
    }

    static func musicArtwork() -> Data? {
        let source = wrap(.appleMusic, """
            if (count of artworks of current track) is 0 then return ""
            try
                return raw data of artwork 1 of current track
            on error
                return data of artwork 1 of current track
            end try
            """)
        guard case .success(let result) = run(source) else { return nil }
        let data = result.data
        return data.isEmpty ? nil : data
    }

    /// Checks once more that the player runs (it may have just quit), and gives up on one that hangs.
    private static func wrap(_ player: MusicPlayer, _ body: String) -> String {
        """
        if application id "\(player.bundleID)" is running then
            with timeout of 5 seconds
                tell application id "\(player.bundleID)"
                    \(body)
                end tell
            end timeout
        end if
        """
    }

    private struct ScriptError: Error {
        let code: Int
    }

    private static func run(_ source: String) -> Result<NSAppleEventDescriptor, ScriptError> {
        autoreleasepool {
            guard let script = NSAppleScript(source: source) else { return .failure(ScriptError(code: 0)) }
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if let error {
                return .failure(ScriptError(code: (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0))
            }
            return .success(result)
        }
    }

    /// Nil for "missing value", which comes as a type instead of a text.
    private static func text(_ item: NSAppleEventDescriptor?) -> String? {
        let typeCode: DescType = 0x7479_7065 // 'type'
        guard let item, item.descriptorType != typeCode else { return nil }
        return item.stringValue
    }
}
