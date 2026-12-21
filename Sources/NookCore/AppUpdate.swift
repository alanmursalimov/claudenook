import Foundation

/// A dotted version like "0.2.10" (a leading "v" is fine). Missing parts count as 0.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let parts: [Int]
    public let description: String

    /// nil unless every part is a plain number, so "dev" or "1.0-beta" never count as a version.
    public init?(_ text: String) {
        let bare = text.hasPrefix("v") ? String(text.dropFirst()) : text
        var parts: [Int] = []
        for piece in bare.split(separator: ".", omittingEmptySubsequences: false) {
            guard !piece.isEmpty, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(piece) else { return nil }
            parts.append(number)
        }
        self.parts = parts
        description = bare
    }

    private func part(_ index: Int) -> Int { index < parts.count ? parts[index] : 0 }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for index in 0..<max(a.parts.count, b.parts.count) where a.part(index) != b.part(index) {
            return a.part(index) < b.part(index)
        }
        return false
    }
}

/// The newest GitHub release. Found through the release page's own redirect rather than GitHub's API,
/// which only answers 60 anonymous requests an hour per address (easily used up on a shared network).
public struct AppRelease: Equatable, Sendable {
    private static let base = "https://github.com/alanmursalimov/claudenook/releases/"
    /// Redirects to the page of the newest release.
    public static let latest = URL(string: base + "latest")!

    public let version: AppVersion
    public let download: URL

    /// - Parameter page: where `latest` led, like `…/releases/tag/v0.2.4`. nil if that isn't a release here.
    public init?(page: URL) {
        let prefix = Self.base + "tag/"
        guard page.absoluteString.hasPrefix(prefix) else { return nil }
        let tag = String(page.absoluteString.dropFirst(prefix.count))
        guard let version = AppVersion(tag), let url = URL(string: Self.base + "download/\(tag)/ClaudeNook.zip") else { return nil }
        self.version = version
        download = url
    }
}
