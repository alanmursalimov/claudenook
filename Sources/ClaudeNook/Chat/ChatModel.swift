import Foundation
import NookCore

final class ChatModel: ObservableObject {
    enum Role { case user, assistant, error }

    struct Message: Identifiable, Equatable {
        let id = UUID()
        var role: Role
        var text: String
        var streaming = false
        var model: String?
    }

    @Published private(set) var messages: [Message] = []
    @Published var input = ""
    @Published private(set) var isStreaming = false
    /// "Thinking…", "Searching the web…" while a reply is on its way.
    @Published private(set) var phase: String?
    @Published private(set) var scrollToken = 0
    @Published var modelId: String {
        didSet { UserDefaults.standard.set(modelId, forKey: SettingsKey.model) }
    }

    /// (busy, label) whenever a reply starts or ends.
    var onBusyChanged: ((Bool, String?) -> Void)?

    private var sessionId: String?
    private var client: ClaudeCLIClient?
    private var gotDeltas = false
    private var needsBreak = false
    private var cancelled = false

    init() {
        modelId = UserDefaults.standard.string(forKey: SettingsKey.model) ?? ClaudeModel.defaultID
    }

    var model: ClaudeModel { ClaudeModel.named(modelId) }

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        input = ""
        messages.append(Message(role: .user, text: text))
        messages.append(Message(role: .assistant, text: "", streaming: true, model: model.short))
        isStreaming = true
        gotDeltas = false
        needsBreak = false
        cancelled = false
        phase = "Thinking…"
        scrollToken += 1
        onBusyChanged?(true, model.short)

        let client = ClaudeCLIClient(prompt: text, model: modelId, resume: sessionId,
                                     customPath: UserDefaults.standard.string(forKey: SettingsKey.claudePath))
        self.client = client
        do {
            try client.start(
                onEvent: { [weak self] event in self?.handle(event) },
                onExit: { [weak self] status, stderr in self?.finish(status: status, stderr: stderr) }
            )
        } catch {
            finish(status: -1, stderr: error.localizedDescription)
        }
    }

    func stop() {
        guard isStreaming else { return }
        cancelled = true
        client?.cancel()
    }

    func newChat() {
        stop()
        messages = []
        sessionId = nil
        phase = nil
    }

    /// Puts text into the input field (used by "Ask about clipboard").
    func prefill(_ text: String) {
        input = text
    }

    // MARK: Stream handling

    private func handle(_ event: StreamEvent) {
        switch event {
        case .started(let id, _):
            sessionId = id
        case .textDelta(let text):
            if needsBreak, let last = messages.last, !last.text.isEmpty { append("\n\n") }
            needsBreak = false
            gotDeltas = true
            phase = nil
            append(text)
        case .thinking:
            if !gotDeltas { phase = "Thinking…" }
        case .toolUse(let name):
            needsBreak = true
            phase = name.lowercased().contains("search") ? "Searching the web…" : "Using \(name)…"
        case .assistantText(let text):
            if !gotDeltas { append(text) }
        case .result(let text, let isError, let id):
            if let id { sessionId = id }
            if isError {
                failLast(text?.isEmpty == false ? text! : "Claude couldn't finish that reply.")
            } else if let text, lastAssistantText().isEmpty {
                append(text)
            }
        case .ignored:
            break
        }
    }

    private func finish(status: Int32, stderr: String) {
        if let index = messages.indices.last, messages[index].role == .assistant {
            messages[index].streaming = false
            if messages[index].text.isEmpty {
                if cancelled {
                    messages[index].text = "Stopped."
                } else if status != 0 {
                    failLast(Self.explain(status: status, stderr: stderr))
                } else {
                    messages[index].text = "(No reply)"
                }
            }
        }
        isStreaming = false
        phase = nil
        client = nil
        scrollToken += 1
        onBusyChanged?(false, nil)
    }

    private func append(_ text: String) {
        guard let index = messages.indices.last, messages[index].role == .assistant else { return }
        messages[index].text += text
        scrollToken += 1
    }

    private func lastAssistantText() -> String {
        messages.last(where: { $0.role == .assistant })?.text ?? ""
    }

    private func failLast(_ text: String) {
        guard let index = messages.indices.last else { return }
        if messages[index].role == .assistant && !messages[index].text.isEmpty {
            messages.append(Message(role: .error, text: text))
        } else {
            messages[index].role = .error
            messages[index].text = text
            messages[index].streaming = false
        }
    }

    static func explain(status: Int32, stderr: String) -> String {
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 127 || detail.contains("command not found") {
            return "Couldn't find the `claude` command. Install Claude Code, or set its path in ClaudeNook Settings."
        }
        let lower = detail.lowercased()
        if lower.contains("login") || lower.contains("authenticat") || lower.contains("api key") {
            return "Claude Code isn't signed in. Run `claude` in Terminal once and sign in, then try again."
        }
        let tail = detail.split(separator: "\n").suffix(3).joined(separator: "\n")
        return tail.isEmpty ? "Claude Code stopped unexpectedly (exit \(status))." : tail
    }
}
