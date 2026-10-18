import Foundation
import XCTest

/// A backend on any `*.invalid` host for tests that drive the real stores:
/// it completes the device handshake every connection makes and passes every
/// other request to `handler`.
final class StubBackendURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, Data))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".invalid") == true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                let (status, data) = try await Self.response(to: request)
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {}

    @MainActor
    private static func response(to request: URLRequest) async throws -> (Int, Data) {
        switch request.url?.path {
        case "/v1/devices/register":
            return (200, Data(#"{"device":{"id":"test-device"},"token":"test-token"}"#.utf8))
        case "/health":
            return (200, Data(#"{"ok":true,"auth_required":true}"#.utf8))
        case "/v1/auth/check":
            return (200, Data(#"{"ok":true,"auth_kind":"device"}"#.utf8))
        default:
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
