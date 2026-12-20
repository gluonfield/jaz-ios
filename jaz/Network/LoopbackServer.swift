import Foundation
import Network
import UIKit

/// A small HTTP server on the phone's own address, for sign-ins that can send
/// the browser back only to the device it runs on.
///
/// iOS reclaims a listening socket while the app is suspended, which happens
/// when someone leaves for a password or an approval in another app, so the
/// server listens again on the same port when the app returns.
@MainActor
final class LoopbackServer {
    struct Response {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()

        static let badRequest = Response(status: 400)
    }

    private let respond: @MainActor (_ target: String) async -> Response
    private var listener: NWListener?
    private var port: NWEndpoint.Port?
    private var ready: CheckedContinuation<UInt16, Error>?
    private var connections: [NWConnection] = []
    private var foreground: (any NSObjectProtocol)?

    /// `respond` answers a GET for its path and query.
    init(respond: @escaping @MainActor (_ target: String) async -> Response) {
        self.respond = respond
    }

    /// Starts listening and returns the port.
    func start() async throws -> UInt16 {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                ready = continuation
                foreground = NotificationCenter.default.addObserver(
                    forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.listenAgain() }
                }
                listen(on: .any)
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    func stop() {
        if let foreground { NotificationCenter.default.removeObserver(foreground) }
        foreground = nil
        port = nil
        listener?.cancel()
        listener = nil
        for connection in connections { connection.cancel() }
        connections.removeAll()
        finishStarting(.failure(CancellationError()))
    }

    private func listen(on port: NWEndpoint.Port) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in self?.changed(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in self?.accept(connection) }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            finishStarting(.failure(error))
        }
    }

    /// Replaces the listener once the old one has let go of the port.
    private func listenAgain() {
        guard let port, let listener else { return }
        listener.stateUpdateHandler = { [weak self] state in
            guard case .cancelled = state else { return }
            Task { @MainActor [weak self] in
                guard let self, self.port != nil else { return }
                self.listen(on: port)
            }
        }
        listener.cancel()
    }

    private func changed(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener?.port else { return }
            self.port = port
            finishStarting(.success(port.rawValue))
        case .failed(let error):
            finishStarting(.failure(error))
        default:
            break
        }
    }

    private func finishStarting(_ result: Result<UInt16, Error>) {
        let pending = ready
        ready = nil
        pending?.resume(with: result)
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 8 else {
            connection.cancel()
            return
        }
        connections.append(connection)
        connection.start(queue: .main)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            Task { @MainActor [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                let buffer = buffer + (data ?? Data())
                if buffer.count > 65_536 || error != nil {
                    self.close(connection)
                } else if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                    await self.answer(connection, request: buffer)
                } else if complete {
                    self.close(connection)
                } else {
                    self.read(connection, buffer: buffer)
                }
            }
        }
    }

    private func answer(_ connection: NWConnection, request: Data) async {
        let line = String(decoding: request, as: UTF8.self).prefix { !$0.isNewline }.split(separator: " ")
        var response = Response.badRequest
        if line.count == 3, line[0] == "GET" {
            response = await respond(String(line[1]))
        }
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        headers["Cache-Control"] = "no-store"
        headers["Referrer-Policy"] = "no-referrer"
        let head = "HTTP/1.1 \(response.status) \r\n" + headers.map { "\($0): \($1)\r\n" }.joined() + "\r\n"
        connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor [weak self] in self?.close(connection) }
        })
    }

    private func close(_ connection: NWConnection) {
        connection.cancel()
        connections.removeAll { $0 === connection }
    }
}
