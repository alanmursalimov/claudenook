import Foundation
import Network
import NookCore

/// Listens on 127.0.0.1 for the JSON that Claude Code hooks POST to `/hook`.
final class HookServer {
    var onEvent: ((HookEvent) -> Void)?
    private(set) var port: UInt16 = 0
    private(set) var lastError: String?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "claudenook.hooks")

    func start(port: UInt16) {
        stop()
        self.port = port
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            lastError = "Invalid port \(port)"
            return
        }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: params, on: nwPort)
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    self?.lastError = "Hook listener failed: \(error)"
                    NSLog("ClaudeNook: hook listener failed: \(error)")
                }
            }
            listener.start(queue: queue)
            self.listener = listener
            lastError = nil
        } catch {
            lastError = "Couldn't listen on port \(port): \(error.localizedDescription)"
            NSLog("ClaudeNook: \(lastError ?? "")")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }

            switch HTTPRequest.parse(buffer) {
            case .complete(let request):
                let ok = request.path == "/hook" || request.path == "/health"
                self.reply(connection, HTTPRequest.response(status: ok ? 200 : 404, text: ok ? "ok" : ""))
                if request.path == "/hook", let event = HookEvent.decode(request.body) {
                    DispatchQueue.main.async { self.onEvent?(event) }
                }
            case .invalid:
                self.reply(connection, HTTPRequest.response(status: 400))
            case .incomplete:
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func reply(_ connection: NWConnection, _ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }
}
