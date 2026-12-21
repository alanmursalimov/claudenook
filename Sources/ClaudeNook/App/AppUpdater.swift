import AppKit
import CryptoKit
import NookCore

/// Updates ClaudeNook from its GitHub releases: check, download, verify, swap the app, relaunch.
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private var release: AppRelease?
    private var lastCheck: Date?
    private var timer: Timer?
    /// True while a restart wouldn't interrupt or lose anything.
    private var isQuiet: () -> Bool = { false }

    private static let checkEvery: TimeInterval = 6 * 3600
    private static let tickEvery: TimeInterval = 5 * 60

    private var automatic: Bool { UserDefaults.standard.bool(forKey: SettingsKey.autoUpdate) }

    private var isBusy: Bool {
        switch state {
        case .checking, .installing: return true
        default: return false
        }
    }

    /// nil when not running from an .app with a version (`swift run`): then there's nothing to update.
    private var currentVersion: AppVersion? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap { AppVersion($0) }
    }

    func start(isQuiet: @escaping () -> Bool) {
        self.isQuiet = isQuiet
        let timer = Timer(timeInterval: Self.tickEvery, repeats: true) { [weak self] _ in self?.automaticStep() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.automaticStep() }
    }

    /// Checks every few hours, and installs what was found once nothing would be interrupted.
    func automaticStep() {
        guard automatic, currentVersion != nil, !isBusy else { return }
        if case .available = state {
            if isQuiet() { install(automatically: true) }
        } else if lastCheck.map({ Date().timeIntervalSince($0) >= Self.checkEvery }) ?? true {
            check()
        }
    }

    func check() {
        guard !isBusy else { return }
        guard let current = currentVersion else {
            state = .failed("This is a development build, so it can't update itself.")
            return
        }
        state = .checking
        Task { @MainActor in
            do {
                let found = try await Self.latestRelease()
                lastCheck = Date()
                if found.version > current {
                    release = found
                    state = .available(found.version.description)
                    automaticStep()
                } else {
                    release = nil
                    state = .upToDate
                }
            } catch {
                fail("Couldn't check for updates", error)
            }
        }
    }

    /// Downloads and installs the version that was found, then restarts ClaudeNook.
    func install(automatically: Bool = false) {
        guard !isBusy, let release else { return }
        let version = release.version.description
        let target = Bundle.main.bundleURL
        state = .installing(version)
        Task { @MainActor in
            do {
                try Self.checkReplaceable(target)
                // On the same disk as the app, so the swap is a rename.
                let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                         appropriateFor: target, create: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let newApp = try await Self.fetch(release, into: folder)
                if automatically && !(automatic && isQuiet()) {
                    state = .available(version) // You started using it meanwhile: try again later.
                    return
                }
                _ = try FileManager.default.replaceItemAt(target, withItemAt: newApp)
                try Self.relaunchAfterExit(target)
                NSApp.terminate(nil)
            } catch {
                fail("Couldn't install \(version)", error)
            }
        }
    }

    private func fail(_ what: String, _ error: Error) {
        NSLog("ClaudeNook: \(what): \(error)")
        state = .failed("\(what): \(error.localizedDescription)")
    }

    // MARK: Steps

    private struct UpdateError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static func latestRelease() async throws -> AppRelease {
        var request = URLRequest(url: AppRelease.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try expectOK(response)
        guard let release = AppRelease(json: data) else { throw UpdateError("GitHub's answer had no usable release.") }
        return release
    }

    private static func expectOK(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError("GitHub answered with status \(status).") }
    }

    /// macOS runs a freshly downloaded app from a hidden read-only copy until it's moved in Finder.
    private static func checkReplaceable(_ app: URL) throws {
        let folder = app.deletingLastPathComponent().path
        guard !app.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: folder) else {
            throw UpdateError("Move ClaudeNook to your Applications folder with Finder and open it from there first.")
        }
    }

    /// Downloads and unpacks the release, and makes sure it's the app it claims to be.
    private static func fetch(_ release: AppRelease, into folder: URL) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(from: release.download)
        let zip = folder.appendingPathComponent("ClaudeNook.zip")
        try FileManager.default.moveItem(at: temporary, to: zip)
        try expectOK(response)
        let hash = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        guard hash == release.sha256 else { throw UpdateError("The download doesn't match its checksum.") }

        let unpacked = folder.appendingPathComponent("unpacked", isDirectory: true)
        try await run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        let app = unpacked.appendingPathComponent("ClaudeNook.app", isDirectory: true)
        try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])

        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              (info?["CFBundleShortVersionString"] as? String).flatMap({ AppVersion($0) }) == release.version
        else { throw UpdateError("The download isn't ClaudeNook \(release.version).") }

        let system = ProcessInfo.processInfo.operatingSystemVersion
        if let needed = info?["LSMinimumSystemVersion"] as? String, let minimum = AppVersion(needed),
           let running = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"), running < minimum {
            throw UpdateError("It needs macOS \(needed) or later.")
        }
        return app
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                if finished.terminationStatus == 0 {
                    done.resume()
                } else {
                    let name = (tool as NSString).lastPathComponent
                    done.resume(throwing: UpdateError("The download couldn't be opened (\(name) failed)."))
                }
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(throwing: error)
            }
        }
    }

    /// Opens the new app once this one is gone, so there are never two (they'd share the hook port).
    private static func relaunchAfterExit(_ app: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$2""#,
                             "claudenook-update", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try process.run()
    }
}
