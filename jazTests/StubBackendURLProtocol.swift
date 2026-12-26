import Foundation
import Synchronization
import XCTest

/// A backend on any `*.invalid` host for tests that drive the real stores:
/// it completes the discovery and auth handshake every connection makes and passes every
/// other request to `handler`.
class StubBackendURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, Data))?
    private let loading = Mutex<Task<Void, Never>?>(nil)

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".invalid") == true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    nonisolated override func startLoading() {
        loading.withLock { task in
            task = Task { @MainActor in
                do {
                    try Task.checkCancellation()
                    let (status, data) = try await Self.response(to: request)
                    try Task.checkCancellation()
                    let response = HTTPURLResponse(
                        url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                        headerFields: Self.responseHeaders(to: request)
                    )!
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    guard !Task.isCancelled else {
                        return
                    }
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }
        }
    }

    @MainActor
    class func responseHeaders(to request: URLRequest) -> [String: String] { [:] }

    nonisolated override func stopLoading() {
        loading.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    @MainActor
    class func response(to request: URLRequest) async throws -> (Int, Data) {
        switch request.url?.path {
        case "/.well-known/jaz-server":
            return (200, Data(#"{"ok":true,"mode":"local","auth":"bearer","capabilities":{"queue_mutations":true,"pagination":true}}"#.utf8))
        case "/health":
            return (200, Data(#"{"ok":true,"auth_required":true}"#.utf8))
        case "/v1/auth/check":
            return (200, Data(#"{"ok":true,"auth_kind":"bearer"}"#.utf8))
        case "/v1/auth/logout":
            return (204, Data())
        default:
            if handler == nil, request.url?.path.hasSuffix("/voice/diagnostics") == true {
                return (204, Data())
            }
            return try await XCTUnwrap(handler)(request)
        }
    }
}

extension URLRequest {
    /// The body a test request carried, whether URLSession kept it as data
    /// or handed it over as a stream.
    func bodyData() throws -> Data {
        if let httpBody {
            return httpBody
        }
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count >= 0 else {
                throw stream.streamError ?? URLError(.cannotDecodeContentData)
            }
            if count == 0 {
                break
            }
            data.append(bytes, count: count)
        }
        return data
    }
}

/// Holds a stubbed event stream open and delivers entries as the test sends them.
final class EventStreamURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor private static var open: EventStreamURLProtocol?

    @MainActor static var isOpen: Bool { open != nil }

    /// The request the open stream answers.
    @MainActor static var request: URLRequest? { open?.request }

    @MainActor
    static func send(_ line: String) {
        guard let open else { return }
        open.client?.urlProtocol(open, didLoad: Data("data: \(line)\n\n".utf8))
    }

    @MainActor
    static func heartbeat() {
        guard let open else { return }
        open.client?.urlProtocol(open, didLoad: Data(": keep-alive\n\n".utf8))
    }

    @MainActor
    static func close(throwing error: Error? = nil) {
        guard let stream = open else { return }
        open = nil
        if let error {
            stream.client?.urlProtocol(stream, didFailWithError: error)
        } else {
            stream.client?.urlProtocolDidFinishLoading(stream)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".invalid") == true && request.url?.path.hasSuffix("/events") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        Task { @MainActor in
            Self.open = self
        }
    }

    override func stopLoading() {
        Task { @MainActor in
            if Self.open === self {
                Self.open = nil
            }
        }
    }
}
