import Foundation

nonisolated enum TeleportTransport {
    static func loginURL(in response: HTTPURLResponse) -> URL? {
        guard (300..<400).contains(response.statusCode),
              let location = response.value(forHTTPHeaderField: "Location"),
              let url = URL(string: location, relativeTo: response.url)?.absoluteURL,
              url.scheme == "https", url.user == nil, url.password == nil,
              url.path.hasPrefix("/web/launch/")
        else { return nil }
        return url
    }

    static func perform<Value>(
        _ request: URLRequest,
        send: (URLRequest) async throws -> (Value, URLResponse)
    ) async throws -> (Value, URLResponse) {
        guard let origin = request.url else { throw URLError(.badURL) }
        let revision = await TeleportAuthentication.shared.prepare(for: origin)
        try Task.checkCancellation()
        let result = try await send(request)
        guard let response = result.1 as? HTTPURLResponse,
              loginURL(in: response) != nil
        else { return result }
        try await TeleportAuthentication.shared.authenticate(origin: origin, revision: revision)
        try Task.checkCancellation()
        return try await send(request)
    }
}

nonisolated final class BackendRedirectDelegate: NSObject, URLSessionTaskDelegate {
    static let shared = BackendRedirectDelegate()

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // API requests can contain an auth token or an upload.
        // A login page must never receive a redirected API request.
        completionHandler(nil)
    }
}

extension URLSession {
    nonisolated func backendData(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await TeleportTransport.perform(request) { try await self.data(for: $0) }
    }

    nonisolated func backendUpload(for request: URLRequest, from body: Data) async throws -> (Data, URLResponse) {
        try await TeleportTransport.perform(request) { try await self.upload(for: $0, from: body) }
    }

    nonisolated func backendBytes(for request: URLRequest) async throws -> (AsyncBytes, URLResponse) {
        try await TeleportTransport.perform(request) { try await self.bytes(for: $0) }
    }
}
