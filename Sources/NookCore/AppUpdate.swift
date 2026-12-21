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

/// The newest GitHub release, as far as the updater needs it.
public struct AppRelease: Equatable, Sendable {
    public static let feed = URL(string: "https://api.github.com/repos/alanmursalimov/claudenook/releases/latest")!
    public static let page = URL(string: "https://github.com/alanmursalimov/claudenook/releases/latest")!
    static let assetName = "ClaudeNook.zip"
    static let downloadPrefix = "https://github.com/alanmursalimov/claudenook/releases/download/"

    public let version: AppVersion
    public let download: URL
    /// Lowercase hex SHA-256 of the download.
    public let sha256: String

    /// Reads GitHub's "latest release" reply. nil if there's no .zip with a checksum from this repository.
    public init?(json data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = root["tag_name"] as? String, let version = AppVersion(tag),
              let assets = root["assets"] as? [[String: Any]],
              let asset = assets.first(where: { $0["name"] as? String == Self.assetName }),
              let link = asset["browser_download_url"] as? String, link.hasPrefix(Self.downloadPrefix),
              let url = URL(string: link),
              let digest = (asset["digest"] as? String)?.lowercased(), digest.hasPrefix("sha256:")
        else { return nil }
        let hex = String(digest.dropFirst("sha256:".count))
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        self.version = version
        download = url
        sha256 = hex
    }
}
