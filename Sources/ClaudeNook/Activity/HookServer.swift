import Foundation
import Network
import NookCore

/// Listens on 127.0.0.1 for the JSON that Claude Code hooks POST to `/hook`, and for permission
/// requests on `/permission`, which stay open until you answer them in the notch.
final class HookServer {
    var onEvent: ((HookEvent) -> Void)?
    /// A permission request arrived (main queue). Call `respond` once, on any queue, to answer it.
    var onPermission: ((UUID, PermissionRequestInfo, _ respond: @escaping (PermissionDecision) -> Void) -> Void)?
    /// A waiting permission request went away without an answer from us (main queue): the hook was
    /// stopped (Ctrl-C, Claude Code answered elsewhere, curl timed out).
    var onPermissionGone: ((UUID) -> Void)?
    private(set) var port: UInt16 = 0
    private(set) var lastError: String?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "claudenook.hooks")
    /// Permission requests waiting for an answer. Only touched on `queue`.
    private var waiting: [UUID: (connection: NWConnection, info: PermissionRequestInfo)] = [:]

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
                if request.route == "/permission" {
                    self.holdForPermission(connection, request)
                    return
                }
                let ok = request.route == "/hook" || request.route == "/health"
                self.reply(connection, HTTPRequest.response(status: ok ? 200 : 404, text: ok ? "ok" : ""))
                if request.route == "/hook", let event = HookEvent.decode(request.body) {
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

    // MARK: Permission requests (all on `queue`)

    private func holdForPermission(_ connection: NWConnection, _ request: HTTPRequest) {
        guard let info = PermissionRequestInfo.decode(request.body) else {
            // Not something we understand: no decision, Claude Code asks as usual.
            reply(connection, HTTPRequest.response(contentType: "application/json", body: Data()))
            return
        }
        let id = UUID()
        waiting[id] = (connection: connection, info: info)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.dropPermission(id)
            default:
                break
            }
        }
        watchForHangUp(connection, id)
        let respond: (PermissionDecision) -> Void = { [weak self] decision in
            guard let self else { return }
            self.queue.async { self.answerPermission(id, decision) }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let onPermission = self.onPermission {
                onPermission(id, info, respond)
            } else {
                respond(.passToTerminal)
            }
        }
    }

    /// curl never sends more after its body, so any read that ends means it hung up.
    private func watchForHangUp(_ connection: NWConnection, _ id: UUID) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self, self.waiting[id] != nil else { return }
            if isComplete || error != nil {
                self.dropPermission(id)
            } else {
                self.watchForHangUp(connection, id)
            }
        }
    }

    private func answerPermission(_ id: UUID, _ decision: PermissionDecision) {
        guard let entry = waiting.removeValue(forKey: id) else { return }
        let body = entry.info.responseBody(for: decision)
        reply(entry.connection, HTTPRequest.response(contentType: "application/json", body: body))
    }

    private func dropPermission(_ id: UUID) {
        guard let entry = waiting.removeValue(forKey: id) else { return }
        entry.connection.cancel()
        DispatchQueue.main.async { [weak self] in self?.onPermissionGone?(id) }
    }

    private func reply(_ connection: NWConnection, _ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }
}
