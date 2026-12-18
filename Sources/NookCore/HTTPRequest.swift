import Foundation

/// A tiny HTTP/1.1 request reader for the local hook endpoint.
public struct HTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let body: Data

    public enum ParseResult: Equatable, Sendable {
        case incomplete
        case invalid
        case complete(HTTPRequest)
    }

    public static let maxSize = 1_000_000

    public static func parse(_ data: Data) -> ParseResult {
        if data.count > maxSize { return .invalid }
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let headerEnd = data.range(of: separator) else { return .incomplete }

        let head = String(decoding: data[data.startIndex..<headerEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .invalid }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid }

        var length = 0
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                guard let value = Int(parts[1].trimmingCharacters(in: .whitespaces)), value >= 0 else {
                    return .invalid
                }
                length = value
            }
        }

        let bodyStart = headerEnd.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<(bodyStart + length)]
        return .complete(HTTPRequest(method: String(requestLine[0]), path: String(requestLine[1]), body: Data(body)))
    }

    /// The path without a query string, e.g. "/permission".
    public var route: String {
        path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
    }

    public static func response(status: Int = 200, text: String = "") -> Data {
        response(status: status, contentType: "text/plain", body: Data(text.utf8))
    }

    public static func response(status: Int = 200, contentType: String, body: Data) -> Data {
        let reason = status == 200 ? "OK" : (status == 404 ? "Not Found" : "Bad Request")
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
