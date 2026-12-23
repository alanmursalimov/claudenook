import AppKit
import SwiftUI
import NookCore

/// Now playing: artwork, title, artist, progress and buttons, for Spotify and Apple Music.
struct MusicWidget: View {
    let size: BoxCardSize
    @ObservedObject private var music = MusicModel.shared

    var body: some View {
        WidgetCard(size: size) { space in
            content(space)
        }
        .onAppear { music.start() }
        .onDisappear { music.stop() }
    }

    @ViewBuilder
    private func content(_ space: CGSize) -> some View {
        if let track = music.current {
            switch size {
            case .compact: MusicCompact(music: music, track: track, space: space)
            case .tall: MusicTall(music: music, track: track, space: space)
            }
        } else if music.needsPermission {
            WidgetHint(size: size, symbol: "lock", text: "Allow ClaudeNook to control your music player.",
                       actionTitle: "Open Settings", action: music.openAutomationSettings)
        } else {
            MusicEmpty(music: music, size: size, space: space)
        }
    }
}

/// One line next to a small picture.
private struct MusicCompact: View {
    @ObservedObject var music: MusicModel
    let track: NowPlaying
    let space: CGSize

    var body: some View {
        let art = min(space.height, 48)
        HStack(spacing: 8) {
            MusicArtwork(music: music, track: track, side: art)
            VStack(alignment: .leading, spacing: 2) {
                MusicTitles(track: track, titleSize: 11, artistSize: 9.5, lines: 1)
                if space.height >= 44 && track.duration > 0 {
                    MusicProgress(track: track, readAt: music.readAt, showsTimes: false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MusicButtons(music: music, track: track, playSize: 24, showsSkip: space.width >= 205, spacing: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The whole column: a bigger picture, beside or above the rest.
private struct MusicTall: View {
    @ObservedObject var music: MusicModel
    let track: NowPlaying
    let space: CGSize

    var body: some View {
        if space.width >= 260 {
            HStack(spacing: 12) {
                MusicArtwork(music: music, track: track, side: min(space.height, 130, space.width * 0.42))
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(text: track.player.name, systemImage: "music.note")
                    Spacer(minLength: 0)
                    MusicTitles(track: track, titleSize: 14, artistSize: 11, lines: 2)
                    progress
                    MusicButtons(music: music, track: track, playSize: 30, showsSkip: true, spacing: 8)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                CardTitle(text: track.player.name, systemImage: "music.note")
                MusicArtwork(music: music, track: track, side: max(36, min(space.height - 112, 72)))
                Spacer(minLength: 0)
                MusicTitles(track: track, titleSize: 12, artistSize: 10, lines: 1)
                progress
                MusicButtons(music: music, track: track, playSize: 26, showsSkip: true, spacing: 6)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var progress: some View {
        if track.duration > 0 {
            MusicProgress(track: track, readAt: music.readAt, showsTimes: true)
        }
    }
}

/// Clicking the picture brings up the player.
private struct MusicArtwork: View {
    @ObservedObject var music: MusicModel
    let track: NowPlaying
    let side: CGFloat

    var body: some View {
        Button { music.openPlayer(track.player) } label: {
            ZStack {
                ClaudeTheme.cardHigh
                if let image = music.artwork {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.4))
                        .foregroundStyle(ClaudeTheme.orange)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: side > 50 ? 10 : 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(track.player.name)")
    }
}

private struct MusicTitles: View {
    let track: NowPlaying
    let titleSize: CGFloat
    let artistSize: CGFloat
    let lines: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(track.title)
                .font(ClaudeTheme.sans(titleSize, weight: .semibold))
                .foregroundStyle(ClaudeTheme.cream)
                .lineLimit(lines)
            Text(track.artist.isEmpty ? track.album : track.artist)
                .font(ClaudeTheme.sans(artistSize))
                .foregroundStyle(ClaudeTheme.secondary)
                .lineLimit(1)
        }
        .help(track.album.isEmpty ? track.title : "\(track.title) · \(track.album)")
    }
}

/// Moves on by itself between two answers of the player.
private struct MusicProgress: View {
    let track: NowPlaying
    let readAt: Date
    let showsTimes: Bool

    var body: some View {
        TimelineView(.periodic(from: readAt, by: 1)) { context in
            let position = track.position(after: context.date.timeIntervalSince(readAt))
            VStack(spacing: 2) {
                bar(position / max(1, track.duration))
                if showsTimes {
                    HStack {
                        Text(NowPlaying.clock(position))
                        Spacer(minLength: 0)
                        Text(NowPlaying.clock(track.duration))
                    }
                    .font(ClaudeTheme.sans(8.5))
                    .monospacedDigit()
                    .foregroundStyle(ClaudeTheme.tertiary)
                }
            }
        }
    }

    private func bar(_ fraction: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(ClaudeTheme.orange)
                    .frame(width: geo.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: 3)
    }
}

/// Previous, play/pause, next. A lock instead when macOS doesn't let ClaudeNook control the player.
private struct MusicButtons: View {
    @ObservedObject var music: MusicModel
    let track: NowPlaying
    let playSize: CGFloat
    let showsSkip: Bool
    let spacing: CGFloat

    var body: some View {
        if music.needsPermission {
            WidgetIconButton(symbol: "lock", size: playSize, filled: true,
                             help: "Allow ClaudeNook to control \(track.player.name) in Privacy & Security > Automation",
                             action: music.openAutomationSettings)
        } else {
            HStack(spacing: spacing) {
                if showsSkip {
                    WidgetIconButton(symbol: "backward.fill", symbolSize: 10, help: "Previous", action: music.previous)
                }
                WidgetIconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", symbolSize: playSize * 0.42,
                                 size: playSize, filled: true, help: track.isPlaying ? "Pause" : "Play",
                                 action: music.playPause)
                if showsSkip {
                    WidgetIconButton(symbol: "forward.fill", symbolSize: 10, help: "Next", action: music.next)
                }
            }
        }
    }
}

/// Nothing playing: the installed players, one click away.
private struct MusicEmpty: View {
    @ObservedObject var music: MusicModel
    let size: BoxCardSize
    let space: CGSize

    var body: some View {
        switch size {
        case .compact:
            HStack(spacing: 7) {
                Image(systemName: "music.note")
                    .font(.system(size: 13))
                    .foregroundStyle(ClaudeTheme.orange)
                Text(space.width >= 150 ? "Nothing playing" : "Quiet")
                    .font(ClaudeTheme.sans(10.5, weight: .medium))
                    .foregroundStyle(ClaudeTheme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                players(iconSize: 22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .tall:
            VStack(spacing: 10) {
                Image(systemName: "music.note")
                    .font(.system(size: 20))
                    .foregroundStyle(ClaudeTheme.orange)
                Text("Nothing playing")
                    .font(ClaudeTheme.serif(13))
                    .foregroundStyle(ClaudeTheme.secondary)
                HStack(spacing: 10) { players(iconSize: 32) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func players(iconSize: CGFloat) -> some View {
        ForEach(MusicPlayer.allCases, id: \.self) { player in
            if let url = InstalledApp.url(bundleID: player.bundleID) {
                Button { music.openPlayer(player) } label: {
                    Image(nsImage: InstalledApp.icon(url))
                        .resizable()
                        .frame(width: iconSize, height: iconSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(player.name)")
            }
        }
    }
}
