import AppKit
import SwiftUI
import NookCore

/// The last copied texts. Kept in memory only: quitting ClaudeNook forgets them.
final class ClipboardHistoryModel: ObservableObject {
    static let shared = ClipboardHistoryModel()

    @Published private(set) var history = ClipboardClips()
    /// The clip that was just copied back, for its check mark.
    @Published private(set) var copied: ClipboardClip.ID?
    /// The user told macOS not to let ClaudeNook read the clipboard.
    @Published private(set) var isBlocked = false

    private let pasteboard = NSPasteboard.general
    private var lastChange = -1
    private var timer: Timer?
    private var copiedClear: DispatchWorkItem?

    private init() {}

    /// Starts recording the first time the card is shown, and goes on in the background
    /// until the card is taken out of the Box.
    func begin() {
        guard timer == nil else { return }
        lastChange = -1
        check()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard BoxLayoutStore.shared.layout.contains(.clipboardHistory) else {
            timer?.invalidate()
            timer = nil
            history.clear()
            return
        }
        check()
    }

    /// Runs every second: only looks at the contents when something was copied.
    private func check() {
        let change = pasteboard.changeCount
        guard change != lastChange else { return }
        lastChange = change
        let blocked = readingDenied
        if isBlocked != blocked { isBlocked = blocked }
        let types = (pasteboard.types ?? []).map(\.rawValue)
        guard !blocked, !ClipboardClips.shouldSkip(types: types),
              let text = pasteboard.string(forType: .string) else { return }
        history.add(text)
    }

    /// `NSPasteboard.accessBehavior` is .alwaysDeny (3). New in macOS 15.4, so it's asked by name.
    private var readingDenied: Bool {
        guard pasteboard.responds(to: NSSelectorFromString("accessBehavior")) else { return false }
        return (pasteboard.value(forKey: "accessBehavior") as? NSNumber)?.intValue == 3
    }

    func copy(_ clip: ClipboardClip) {
        pasteboard.clearContents()
        pasteboard.setString(clip.text, forType: .string)
        lastChange = pasteboard.changeCount
        history.add(clip.text)
        copied = clip.id
        copiedClear?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.copied = nil }
        copiedClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// Empties the list, not the clipboard itself.
    func clear() {
        history.clear()
    }
}

// MARK: - Card

struct ClipboardHistoryWidget: View {
    let size: BoxCardSize
    @ObservedObject private var clipboard = ClipboardHistoryModel.shared

    var body: some View {
        WidgetCard(size: size) { space in
            if clipboard.history.clips.isEmpty {
                empty
            } else {
                switch size {
                case .compact: compact(space)
                case .tall: list
                }
            }
        }
        .onAppear { clipboard.begin() }
        .animation(.easeOut(duration: 0.18), value: clipboard.history)
    }

    @ViewBuilder private var empty: some View {
        if clipboard.isBlocked {
            WidgetHint(size: size, symbol: "lock", text: "macOS doesn't let ClaudeNook read the clipboard.",
                       actionTitle: "Open Settings", action: openPrivacySettings)
        } else {
            WidgetHint(size: size, symbol: "doc.on.clipboard", text: "Texts you copy show up here.")
        }
    }

    /// The newest clips in one or two lines, more of them side by side when it's wide.
    private func compact(_ space: CGSize) -> some View {
        let rows = space.height >= 46 ? 2 : 1
        let columns = max(1, Int(space.width / 150))
        let clips = Array(clipboard.history.clips.prefix(rows * columns))
        return VStack(spacing: 2) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(clips.dropFirst(row * columns).prefix(columns)) { clip in
                        ClipButton(clip: clip, copied: clipboard.copied == clip.id) { clipboard.copy(clip) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The rows have their own padding; line their icons up with the other cards.
        .padding(.horizontal, -4)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                CardTitle(text: "Clipboard", systemImage: "doc.on.clipboard").lineLimit(1)
                Spacer(minLength: 0)
                Button("Clear") { clipboard.clear() }
                    .buttonStyle(.plain)
                    .font(ClaudeTheme.sans(9, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.secondary)
                    .help("Forget these texts")
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 1) {
                    ForEach(clipboard.history.clips) { clip in
                        ClipButton(clip: clip, copied: clipboard.copied == clip.id) { clipboard.copy(clip) }
                    }
                }
            }
            .padding(.horizontal, -4)
        }
    }

    private func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") else { return }
        NSWorkspace.shared.open(url)
    }
}

private struct ClipButton: View {
    let clip: ClipboardClip
    let copied: Bool
    let copy: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(copied ? ClaudeTheme.green : ClaudeTheme.orange)
                    .frame(width: 12)
                Text(clip.preview)
                    .font(ClaudeTheme.sans(10.5))
                    .foregroundStyle(ClaudeTheme.cream)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? ClaudeTheme.cardHigh : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(copied ? "Copied" : "Copy again")
    }
}
