import AppKit
import SwiftUI

/// The card background, with the room inside it handed to the content.
struct WidgetCard<Content: View>: View {
    let size: BoxCardSize
    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size == .tall ? 14 : 12, style: .continuous)
        let side: CGFloat = 10
        let top: CGFloat = size == .tall ? 10 : 6
        GeometryReader { geo in
            let space = CGSize(width: max(0, geo.size.width - side * 2), height: max(0, geo.size.height - top * 2))
            content(space)
                .frame(width: space.width, height: space.height, alignment: size == .tall ? .topLeading : .leading)
                .padding(.horizontal, side)
                .padding(.vertical, top)
        }
        .background(shape.fill(ClaudeTheme.card))
        .clipShape(shape)
        .overlay(shape.stroke(ClaudeTheme.stroke))
    }
}

/// A small round button inside a card.
struct WidgetIconButton: View {
    let symbol: String
    var symbolSize: CGFloat = 11
    var size: CGFloat = 24
    var filled = false
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(filled ? ClaudeTheme.ink : ClaudeTheme.cream)
                .frame(width: size, height: size)
                .background(Circle().fill(background))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }

    private var background: Color {
        if filled { return hovering ? ClaudeTheme.orangeSoft : ClaudeTheme.orange }
        return hovering ? ClaudeTheme.cardHigh : .clear
    }
}

/// What a card says when it has nothing to show yet, with one thing to do about it.
struct WidgetHint: View {
    let size: BoxCardSize
    let symbol: String
    let text: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        switch size {
        case .compact:
            Button(action: action) {
                HStack(spacing: 7) {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(ClaudeTheme.orange)
                    Text(text)
                        .font(ClaudeTheme.sans(10, weight: .medium))
                        .foregroundStyle(ClaudeTheme.secondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if actionTitle != nil {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(ClaudeTheme.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(actionTitle == nil)
            .help(actionTitle ?? "")
        case .tall:
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(ClaudeTheme.orange)
                Text(text)
                    .font(ClaudeTheme.sans(10.5))
                    .foregroundStyle(ClaudeTheme.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                if let actionTitle {
                    Button(actionTitle, action: action).buttonStyle(PillButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// An installed app: where it is and its icon.
enum InstalledApp {
    static func url(bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static func icon(_ url: URL) -> NSImage {
        NSWorkspace.shared.icon(forFile: url.path)
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Requests of the cards. Nothing is stored on disk and no cookies are kept.
enum WidgetNetwork {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    /// The body of a successful answer, or nil. Calls back on the main thread.
    static func load(_ url: URL, completion: @escaping (Data?) -> Void) {
        session.dataTask(with: url) { data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            DispatchQueue.main.async { completion(ok ? data : nil) }
        }.resume()
    }
}

/// Small JSON values in the user defaults.
enum WidgetDefaults {
    static func load<Value: Decodable>(_ key: String) -> Value? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    static func save<Value: Encodable>(_ value: Value, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
