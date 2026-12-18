import Foundation

/// One line of `claude -p --output-format stream-json --verbose --include-partial-messages`.
public enum StreamEvent: Equatable, Sendable {
    case started(sessionId: String, model: String?)
    case textDelta(String)
    case thinking
    case toolUse(String)
    /// A complete assistant message (sent after its deltas).
    case assistantText(String)
    case result(text: String?, isError: Bool, sessionId: String?)
    case ignored
}

public enum StreamJSONParser {
    public static func parse(line: String) -> StreamEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any],
              let type = json["type"] as? String
        else { return .ignored }

        switch type {
        case "system":
            guard (json["subtype"] as? String) == "init", let id = json["session_id"] as? String else {
                return .ignored
            }
            return .started(sessionId: id, model: json["model"] as? String)

        case "stream_event":
            guard let event = json["event"] as? [String: Any], let eventType = event["type"] as? String else {
                return .ignored
            }
            if eventType == "content_block_delta", let delta = event["delta"] as? [String: Any] {
                switch delta["type"] as? String {
                case "text_delta":
                    if let text = delta["text"] as? String { return .textDelta(text) }
                case "thinking_delta", "signature_delta":
                    return .thinking
                default:
                    break
                }
            }
            if eventType == "content_block_start", let block = event["content_block"] as? [String: Any] {
                switch block["type"] as? String {
                case "tool_use", "server_tool_use":
                    return .toolUse((block["name"] as? String) ?? "Tool")
                case "thinking", "redacted_thinking":
                    return .thinking
                default:
                    break
                }
            }
            return .ignored

        case "assistant":
            guard let message = json["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]]
            else { return .ignored }
            let text = content
                .filter { ($0["type"] as? String) == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
            return text.isEmpty ? .ignored : .assistantText(text)

        case "result":
            let isError = (json["is_error"] as? Bool) ?? ((json["subtype"] as? String) != "success")
            return .result(text: json["result"] as? String, isError: isError,
                           sessionId: json["session_id"] as? String)

        default:
            return .ignored
        }
    }
}

/// Splits a byte stream into complete lines.
public struct LineBuffer: Sendable {
    private var pending = Data()

    public init() {}

    public mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let index = pending.firstIndex(of: 0x0A) {
            let lineData = pending[pending.startIndex..<index]
            lines.append(String(decoding: lineData, as: UTF8.self))
            pending.removeSubrange(pending.startIndex...index)
        }
        return lines
    }

    /// Whatever is left after the stream ended without a final newline.
    public mutating func flush() -> String? {
        defer { pending = Data() }
        guard !pending.isEmpty else { return nil }
        return String(decoding: pending, as: UTF8.self)
    }
}
