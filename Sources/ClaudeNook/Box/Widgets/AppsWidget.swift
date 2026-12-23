import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NookCore

/// An app the user picked. The bundle id finds it again when it moves.
struct FavouriteApp: Codable, Equatable, Identifiable {
    var path: String
    var bundleID: String?

    var id: String { path }

    var name: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    /// Where the app is now, or nil when it's gone.
    var url: URL? {
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        return bundleID.flatMap { InstalledApp.url(bundleID: $0) }
    }
}

final class FavouriteAppsModel: ObservableObject {
    static let shared = FavouriteAppsModel()

    static let limit = 12
    private static let key = "boxFavouriteApps"

    @Published private(set) var apps: [FavouriteApp]

    private init() {
        apps = WidgetDefaults.load(Self.key) ?? Self.defaults()
    }

    /// Common apps, of which only the installed ones are taken.
    private static func defaults() -> [FavouriteApp] {
        let common = [
            "com.anthropic.claudefordesktop", "com.apple.Safari", "com.apple.mail", "com.apple.Notes",
            "com.apple.Photos", "com.apple.Terminal", "com.apple.systempreferences",
        ]
        return common.compactMap { id in
            InstalledApp.url(bundleID: id).map { FavouriteApp(path: $0.path, bundleID: id) }
        }
    }

    var isFull: Bool { apps.count >= Self.limit }

    func remove(_ app: FavouriteApp) {
        apps.removeAll { $0 == app }
        WidgetDefaults.save(apps, Self.key)
    }

    /// Asks for apps with the usual open panel.
    func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !isFull && !apps.contains(where: { $0.path == url.path }) {
            apps.append(FavouriteApp(path: url.path, bundleID: Bundle(url: url)?.bundleIdentifier))
        }
        WidgetDefaults.save(apps, Self.key)
    }
}

// MARK: - Card

/// Icons of the chosen apps; a click opens one.
struct AppsWidget: View {
    let size: BoxCardSize
    @ObservedObject private var favourites = FavouriteAppsModel.shared

    var body: some View {
        WidgetCard(size: size) { space in
            if favourites.apps.isEmpty {
                WidgetHint(size: size, symbol: "square.grid.2x2", text: "Choose your favourite apps.",
                           actionTitle: "Open Settings", action: { SettingsWindowController.shared.show() })
            } else {
                switch size {
                case .compact: row(space)
                case .tall: grid
                }
            }
        }
    }

    /// Scrolls sideways when there are more than fit.
    private func row(_ space: CGSize) -> some View {
        let icon = min(36, max(20, space.height))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(favourites.apps) { app in
                    AppIconButton(app: app, iconSize: icon, showsName: false)
                }
            }
            .frame(minWidth: space.width, minHeight: space.height, alignment: .leading)
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardTitle(text: "Apps", systemImage: "square.grid.2x2")
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 6)], spacing: 8) {
                    ForEach(favourites.apps) { app in
                        AppIconButton(app: app, iconSize: 32, showsName: true)
                    }
                }
            }
        }
    }
}

private struct AppIconButton: View {
    let app: FavouriteApp
    let iconSize: CGFloat
    let showsName: Bool
    @State private var hovering = false

    var body: some View {
        if let url = app.url {
            Button {
                InstalledApp.open(url)
                AppModel.shared.notch?.close()
            } label: {
                VStack(spacing: 2) {
                    Image(nsImage: InstalledApp.icon(url))
                        .resizable()
                        .frame(width: iconSize, height: iconSize)
                        .scaleEffect(hovering ? 1.08 : 1)
                    if showsName {
                        Text(app.name)
                            .font(ClaudeTheme.sans(8.5))
                            .foregroundStyle(hovering ? ClaudeTheme.cream : ClaudeTheme.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .help("Open \(app.name)")
        }
    }
}

// MARK: - Settings

struct AppsSettingsRows: View {
    @ObservedObject private var favourites = FavouriteAppsModel.shared

    var body: some View {
        LabeledContent("Favourite apps") {
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(favourites.apps) { app in
                    HStack {
                        if let url = app.url {
                            Image(nsImage: InstalledApp.icon(url)).resizable().frame(width: 16, height: 16)
                        }
                        Text(app.name).foregroundStyle(app.url == nil ? .secondary : .primary)
                        Button("Remove") { favourites.remove(app) }
                    }
                }
                Button("Add…") { favourites.pick() }
                    .disabled(favourites.isFull)
            }
        }
    }
}
