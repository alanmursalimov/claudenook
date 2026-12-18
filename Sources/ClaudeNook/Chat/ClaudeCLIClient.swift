import Foundation
import NookCore

/// Runs one turn of `claude --print` and streams its events.
/// Uses your Claude Code login (subscription), so no API key is involved.
final class ClaudeCLIClient {
    static let systemPrompt = """
    You are Claude, answering inside ClaudeNook, a small chat window that drops down from the Mac's notch. \
    The window is narrow, so keep answers short and skimmable unless asked for more. You have your usual \
    tools (reading and writing files, running commands and so on). Tool calls that need permission are \
    shown to the user in the notch to approve or deny, so just make the call: don't ask first in text, and \
    if one is denied, say so briefly and carry on. Files the user attaches (screenshots, images, documents) \
    are saved in ./attachments (or listed by absolute path) and listed in their message: read them with the \
    Read tool (images included) before answering.
    """

    /// Folder the CLI runs in: empty, so no project files or CLAUDE.md get pulled in.
    static var chatDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ClaudeNook", isDirectory: true).appendingPathComponent("chat", isDirectory: true)
    }

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let prompt: String
    private var stderrData = Data()
    private let lock = NSLock()

    /// - Parameter extraDirectories: folders of attached files outside the chat folder, so Read may open them.
    /// - Parameter effort: "low" … "max", or "" to let the model decide.
    /// - Parameter hookPort: ClaudeNook's hook server, which shows the run's permission prompts in the notch.
    init(prompt: String, model: String, effort: String, hookPort: Int, resume sessionId: String?, customPath: String?,
         extraDirectories: [String] = []) {
        self.prompt = prompt
        var claudeArgs = ["--print"]
        // `--add-dir` takes several values: keep each one directly followed by another flag.
        for directory in extraDirectories { claudeArgs += ["--add-dir", directory] }
        claudeArgs += [
            "--model", model,
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--append-system-prompt", Self.systemPrompt,
        ]
        // `--print` can't prompt, so without a PermissionRequest hook every risky tool call is denied.
        if hookPort > 0 { claudeArgs += ["--settings", ChatSettings.json(port: hookPort)] }
        if !effort.isEmpty { claudeArgs += ["--effort", effort] }
        if let sessionId { claudeArgs += ["--resume", sessionId] }
        Self.configureStatic(process, arguments: claudeArgs, customPath: customPath)
        process.currentDirectoryURL = Self.chatDirectory
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    /// Runs `claude` through a login shell so it's found the same way Terminal finds it.
    private static func configureStatic(_ process: Process, arguments: [String], customPath: String?) {
        let script = """
        if [ -n "$CLAUDENOOK_BIN" ]; then exec "$CLAUDENOOK_BIN" "$@"; fi
        if command -v claude >/dev/null 2>&1; then exec claude "$@"; fi
        [ -f "$HOME/.zshrc" ] && source "$HOME/.zshrc" >/dev/null 2>&1
        exec claude "$@"
        """
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", script, "claudenook"] + arguments

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                     "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        let trimmed = customPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            env["CLAUDENOOK_BIN"] = (trimmed as NSString).expandingTildeInPath
        } else {
            env["CLAUDENOOK_BIN"] = nil
        }
        env["CLAUDENOOK_CHAT"] = "1"
        process.environment = env
    }

    /// - Parameters:
    ///   - onEvent: called on the main queue for every stream event.
    ///   - onExit: called on the main queue once, after all output was delivered.
    func start(onEvent: @escaping (StreamEvent) -> Void, onExit: @escaping (Int32, String) -> Void) throws {
        try FileManager.default.createDirectory(at: Self.chatDirectory, withIntermediateDirectories: true)

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.lock.lock()
            if self.stderrData.count < 64_000 { self.stderrData.append(data) }
            self.lock.unlock()
        }

        try process.run()

        // The prompt goes in on stdin, so it can never be mistaken for a flag.
        let input = stdinPipe.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async { [prompt] in
            input.write(Data(prompt.utf8))
            try? input.close()
        }

        let output = stdoutPipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = LineBuffer()
            while true {
                let data = output.availableData
                if data.isEmpty { break }
                for line in buffer.append(data) {
                    let event = StreamJSONParser.parse(line: line)
                    if event != .ignored { DispatchQueue.main.async { onEvent(event) } }
                }
            }
            if let rest = buffer.flush() {
                let event = StreamJSONParser.parse(line: rest)
                if event != .ignored { DispatchQueue.main.async { onEvent(event) } }
            }
            self?.process.waitUntilExit()
            self?.stderrPipe.fileHandleForReading.readabilityHandler = nil
            let status = self?.process.terminationStatus ?? -1
            let errorText: String = {
                guard let self else { return "" }
                self.lock.lock()
                defer { self.lock.unlock() }
                return String(decoding: self.stderrData, as: UTF8.self)
            }()
            DispatchQueue.main.async { onExit(status, errorText) }
        }
    }

    func cancel() {
        if process.isRunning { process.terminate() }
    }

    /// Runs `claude --version` for the Settings "Test" button.
    static func checkVersion(customPath: String?, completion: @escaping (Result<String, Error>) -> Void) {
        let process = Process()
        configureStatic(process, arguments: ["--version"], customPath: customPath)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        DispatchQueue.global().async {
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                DispatchQueue.main.async {
                    if process.terminationStatus == 0 {
                        completion(.success(text))
                    } else {
                        completion(.failure(NSError(domain: "ClaudeNook", code: Int(process.terminationStatus),
                                                    userInfo: [NSLocalizedDescriptionKey: text.isEmpty ? "claude wasn't found" : text])))
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
