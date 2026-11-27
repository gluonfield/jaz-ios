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

/// Told the share of an upload's bytes the network has taken, from 0 to 1.
typealias UploadProgress = @Sendable (Double) -> Void

/// Follows one upload's body as it leaves the phone, and refuses redirects
/// as every backend request does.
nonisolated final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    private let progress: UploadProgress

    init(_ progress: @escaping UploadProgress) {
        self.progress = progress
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        BackendRedirectDelegate.shared.urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: request,
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        progress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}

extension URLSession {
    nonisolated func backendData(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await TeleportTransport.perform(request) { try await self.data(for: $0) }
    }

    nonisolated func backendUpload(
        for request: URLRequest, from body: Data, progress: @escaping UploadProgress
    ) async throws -> (Data, URLResponse) {
        let delegate = UploadProgressDelegate(progress)
        return try await TeleportTransport.perform(request) {
            try await self.upload(for: $0, from: body, delegate: delegate)
        }
    }

    nonisolated func backendBytes(for request: URLRequest) async throws -> (AsyncBytes, URLResponse) {
        try await TeleportTransport.perform(request) { try await self.bytes(for: $0) }
    }
}
