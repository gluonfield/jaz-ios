import Foundation
import os

private let apiPerformanceLog = Logger(subsystem: "jaz.ios", category: "APIPerformance")

enum ClientPlatformHeader {
    static let name = "X-Jaz-Client-Platform"
    static let mobile = "mobile"
}

enum APIError: LocalizedError, Equatable {
    case invalidURL(String)
    case invalidResponse
    case http(status: Int, message: String)
    case decoding(String)
    case unsupported(String)
    case missingRepository

    var errorDescription: String? {
        switch self {
        case let .invalidURL(value):
            "Invalid backend URL: \(value)"
        case .invalidResponse:
            "The backend returned an invalid response."
        case let .http(_, message):
            message
        case let .decoding(message):
            "Could not read backend response: \(message)"
        case let .unsupported(message):
            message
        case .missingRepository:
            "Connect to a Jaz backend first."
        }
    }
}

extension APIError {
    /// A response that arrived but could not be read, naming the field at fault.
    static func unreadable(_ error: Error) -> APIError {
        .decoding((error as? DecodingError)?.fieldDescription ?? error.localizedDescription)
    }
}

enum SessionRefreshOutcome: Equatable, Sendable {
    case refreshed(String)
    case unauthorized(String)
    case transientError(String)
    case unavailable
}

typealias SessionTokenRefresher = @MainActor @Sendable (_ failedToken: String) async -> SessionRefreshOutcome

final class APIClient {
    private static let backgroundDecodeThreshold = 64 * 1024

    let baseURL: String
    private let tokenState: OSAllocatedUnfairLock<String>
    private let sessionRefresher: SessionTokenRefresher?
    let session: URLSession
    let streamingSession: URLSession

    var currentToken: String {
        tokenState.withLock { $0 }
    }

    func updateToken(_ token: String) {
        tokenState.withLock { $0 = token }
    }
    /// The wait an interactive request is given, or nil when the session was
    /// handed in and so carries every request.
    private let ownTimeout: TimeInterval?
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    /// Sends file bodies, and is made on the first upload. A file takes as
    /// long as the link allows: over a slow or lossy connection a photo
    /// moves in minutes, so the interactive session's cap on a whole request
    /// ends an upload that is still arriving, and nothing of it is stored.
    private(set) lazy var uploadSession: URLSession = {
        guard let ownTimeout else { return session }
        return Self.makeSession { configuration in
            // The last of a body leaves the phone's send buffer unseen, so a
            // stall is judged over longer than an interactive request's:
            // two minutes by default, and twenty for the whole file.
            configuration.timeoutIntervalForRequest = ownTimeout * 4
            configuration.timeoutIntervalForResource = ownTimeout * 40
        }
    }()

    /// Isolated short-timeout session for voice control RPCs (`/v1/settings/voice`,
    /// `/v1/voice/connect`) so SSE streams and transcript teardown bursts cannot
    /// stall or poison a new call's control plane.
    private(set) lazy var voiceControlSession: URLSession = {
        guard ownTimeout != nil else { return session }
        return Self.makeSession { configuration in
            configuration.httpMaximumConnectionsPerHost = 4
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 18
        }
    }()

    init(
        baseURL: String,
        token: String,
        session: URLSession? = nil,
        timeoutSeconds: TimeInterval = 30,
        sessionRefresher: SessionTokenRefresher? = nil
    ) {
        self.baseURL = BackendSettings.normalizeBaseURL(baseURL)
        self.tokenState = OSAllocatedUnfairLock(initialState: token)
        self.sessionRefresher = sessionRefresher
        if let session {
            self.session = session
            self.streamingSession = session
            ownTimeout = nil
        } else {
            // Interactive request/response calls (loading a thread, listing
            // sessions, sending a message) must fail fast when connectivity is
            // poor so the UI can surface an error and stay usable.
            self.session = Self.makeSession { configuration in
                // Allow concurrent inline images and interactive API requests to run
                // in parallel over HTTP/1.1 or proxied hops without queueing behind 4 slots.
                configuration.httpMaximumConnectionsPerHost = 12
                // Per-chunk stall detection: fail if no data arrives for this long.
                configuration.timeoutIntervalForRequest = timeoutSeconds
                // Bounded hard cap on the whole request so it can never hang, but
                // generous enough not to kill a steadily-progressing large payload
                // (e.g. a long thread) on a slow link.
                configuration.timeoutIntervalForResource = timeoutSeconds * 2
            }

            // Streaming endpoints (SSE event/agent streams and websockets) are
            // long-lived and own their reconnect/backoff loops, so they get a
            // generous resource timeout but still fail fast on connect instead
            // of stalling the app-level retry behind URLSession's wait.
            self.streamingSession = Self.makeSession { configuration in
                configuration.timeoutIntervalForRequest = timeoutSeconds
            }
            ownTimeout = timeoutSeconds
        }
        decoder = JSONDecoder()
        encoder = JSONEncoder()
    }

    /// A session of the backend's own: nothing cached, no redirect followed,
    /// and its timeouts as `patience` sets them. `waitsForConnectivity` stays
    /// off on purpose: with it on, a request started on a dead or slow link
    /// silently waits — up to the resource timeout — and the caller hangs
    /// with no way to recover, which is what made opening a thread freeze
    /// the screen.
    private static func makeSession(_ patience: (URLSessionConfiguration) -> Void) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        patience(configuration)
        return URLSession(configuration: configuration, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
    }

    enum ConditionalGetResult<Value> {
        case notModified(etag: String?)
        case modified(Value, etag: String?)
    }

    func get<T: Decodable>(_ path: String, onResponse: ((HTTPURLResponse) -> Void)? = nil) async throws -> T {
        try await request(path, method: "GET", body: Optional<Data>.none, onResponse: onResponse)
    }

    /// Sends a conditional GET supporting `If-None-Match` and `304 Not Modified`
    /// with zero JSON decoding when the server reports no changes.
    func getConditional<T: Decodable>(
        _ path: String,
        ifNoneMatch: String? = nil
    ) async throws -> ConditionalGetResult<T> {
        try await withUnauthorizedRetry(path: path) {
            var request = try makeRequest(path: path, method: "GET", body: nil)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let tag = ifNoneMatch?.trimmed, !tag.isEmpty {
                request.setValue(tag, forHTTPHeaderField: "If-None-Match")
            }
            let networkStart = Date()
            let (data, response) = try await session.backendData(for: request)
            let networkMS = apiElapsedMilliseconds(since: networkStart)
            guard let http = response as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }
            let responseETag = http.value(forHTTPHeaderField: "ETag")?.trimmed.nilIfEmpty
            if http.statusCode == 304 {
                let loggedPath = Self.sanitizedLogPath(path)
                apiPerformanceLog.info(
                    "api_request method=GET path=\(loggedPath, privacy: .private) status=304 bytes=0 network_ms=\(networkMS, privacy: .public) decode_ms=0"
                )
                return .notModified(etag: responseETag ?? ifNoneMatch)
            }
            let decoded: T = try await decodeResponse(
                T.self,
                data: data,
                response: response,
                method: "GET",
                path: path,
                networkMS: networkMS,
                onResponse: nil
            )
            return .modified(decoded, etag: responseETag)
        }
    }

    /// Fast-fail GET on the isolated voice control session with one automatic
    /// fresh-socket retry on stale-connection timeouts or drops.
    func getFast<T: Decodable>(
        _ path: String,
        timeout: TimeInterval = 6,
        retryOnStaleSocket: Bool = true,
        onRetry: ((Error) -> Void)? = nil,
        onResponse: ((HTTPURLResponse) -> Void)? = nil
    ) async throws -> T {
        try await requestFast(
            path,
            method: "GET",
            body: Optional<Data>.none,
            timeout: timeout,
            retryOnStaleSocket: retryOnStaleSocket,
            onRetry: onRetry,
            onResponse: onResponse
        )
    }

    func post<T: Decodable, Body: Encodable>(
        _ path: String, body: Body?, onResponse: ((HTTPURLResponse) -> Void)? = nil
    ) async throws -> T {
        let data = try body.map { try encoder.encode($0) }
        return try await request(path, method: "POST", body: data, onResponse: onResponse)
    }

    /// Fast-fail POST on the isolated voice control session with one automatic
    /// fresh-socket retry on stale-connection timeouts or drops.
    func postFast<T: Decodable, Body: Encodable>(
        _ path: String,
        body: Body?,
        timeout: TimeInterval = 12,
        retryOnStaleSocket: Bool = true,
        onRetry: ((Error) -> Void)? = nil,
        onResponse: ((HTTPURLResponse) -> Void)? = nil
    ) async throws -> T {
        let data = try body.map { try encoder.encode($0) }
        return try await requestFast(
            path,
            method: "POST",
            body: data,
            timeout: timeout,
            retryOnStaleSocket: retryOnStaleSocket,
            onRetry: onRetry,
            onResponse: onResponse
        )
    }

    func post<T: Decodable>(_ path: String) async throws -> T {
        try await request(path, method: "POST", body: Optional<Data>.none)
    }

    func postData<Body: Encodable>(_ path: String, body: Body, accept: String = "*/*") async throws -> Data {
        let data = try encoder.encode(body)
        return try await withUnauthorizedRetry(path: path) {
            var request = try makeRequest(path: path, method: "POST", body: data, accept: accept)
            request.setValue(accept, forHTTPHeaderField: "Accept")
            let (responseData, response) = try await session.backendData(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.http(status: http.statusCode, message: errorMessage(from: responseData, response: http))
            }
            return responseData
        }
    }

    /// Posts an already-encoded JSON body and returns the raw response, for
    /// payloads the client relays without decoding.
    func postJSON(_ path: String, json: Data) async throws -> Data {
        try await exchange(path, method: "POST", json: json)
    }

    /// Sends a request with an already-encoded JSON body, if it has one, and
    /// returns the raw response.
    func exchange(_ path: String, method: String, json: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        try await withUnauthorizedRetry(path: path) {
            var request = try makeRequest(path: path, method: method, body: json)
            for (name, value) in headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            let (responseData, response) = try await session.backendData(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.http(status: http.statusCode, message: errorMessage(from: responseData, response: http))
            }
            return responseData
        }
    }

    func getData(_ path: String, accept: String = "*/*", includeCredentials: Bool = true) async throws -> Data {
        try await withUnauthorizedRetry(path: path, includeCredentials: includeCredentials) {
            var request = try makeRequest(path: path, method: "GET", body: nil, accept: accept)
            if !includeCredentials {
                request.setValue(nil, forHTTPHeaderField: "Authorization")
                request.httpShouldHandleCookies = false
            }
            let (responseData, response) = try await session.backendData(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.http(status: http.statusCode, message: errorMessage(from: responseData, response: http))
            }
            return responseData
        }
    }

    struct RawHTTPResponse: Sendable {
        let statusCode: Int
        let data: Data
        let errorMessage: String
    }

    /// Sends a request and returns the raw status and body without throwing on
    /// non-2xx responses, so callers can inspect structured conflict payloads.
    func exchangeRaw(
        _ path: String,
        method: String,
        body: Data? = nil,
        contentType: String = "application/json"
    ) async throws -> RawHTTPResponse {
        for attempt in 0..<2 {
            let sentToken = currentToken
            var request = try makeRequest(path: path, method: method, body: body)
            if body != nil {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            let (responseData, response) = try await session.backendData(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            if http.statusCode == 401, attempt == 0,
               await refreshTokenAfterUnauthorized(for: path, sentToken: sentToken) {
                continue
            }
            return RawHTTPResponse(
                statusCode: http.statusCode,
                data: responseData,
                errorMessage: errorMessage(from: responseData, response: http)
            )
        }
        throw APIError.invalidResponse
    }

    /// Uploads raw binary content via PUT using the long-timeout upload session.
    func putUpload<T: Decodable>(
        _ path: String,
        data: Data,
        contentType: String
    ) async throws -> T {
        try await withUnauthorizedRetry(path: path) {
            var request = URLRequest(url: try makeURL(path))
            request.httpMethod = "PUT"
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.setValue(ClientPlatformHeader.mobile, forHTTPHeaderField: ClientPlatformHeader.name)
            let token = currentToken
            if !token.isEmpty {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let (responseData, response) = try await uploadSession.backendUpload(for: request, from: data) { _ in }
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.http(status: http.statusCode, message: errorMessage(from: responseData, response: http))
            }
            do {
                return try await decode(T.self, from: responseData)
            } catch {
                throw APIError.unreadable(error)
            }
        }
    }

    func put<T: Decodable, Body: Encodable>(_ path: String, body: Body?) async throws -> T {
        let data = try body.map { try encoder.encode($0) }
        return try await request(path, method: "PUT", body: data)
    }

    func patch<T: Decodable, Body: Encodable>(_ path: String, body: Body) async throws -> T {
        try await request(path, method: "PATCH", body: try encoder.encode(body))
    }

    /// Sends a request whose success response has no body worth decoding,
    /// such as 202 Accepted or 204 No Content.
    func send<Body: Encodable>(_ path: String, method: String, body: Body?) async throws {
        let data = try body.map { try encoder.encode($0) }
        try await withUnauthorizedRetry(path: path) {
            let request = try makeRequest(path: path, method: method, body: data)
            let (responseData, response) = try await session.backendData(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.http(status: http.statusCode, message: errorMessage(from: responseData, response: http))
            }
        }
    }

    func uploadMultipart<T: Decodable>(
        _ path: String,
        fieldName: String,
        fileName: String,
        mimeType: String,
        data: Data,
        progress: @escaping UploadProgress
    ) async throws -> T {
        let boundary = "Boundary-\(UUID().uuidString)"
        let body = Self.multipartBody(
            boundary: boundary,
            fieldName: fieldName,
            fileName: fileName,
            mimeType: mimeType,
            data: data
        )
        return try await withUnauthorizedRetry(path: path) {
            var request = URLRequest(url: try makeURL(path))
            request.httpMethod = "POST"
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.setValue(ClientPlatformHeader.mobile, forHTTPHeaderField: ClientPlatformHeader.name)
            let token = currentToken
            if !token.isEmpty {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let (responseData, response) = try await uploadSession.backendUpload(for: request, from: body, progress: progress)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.http(status: http.statusCode, message: errorMessage(from: responseData, response: http))
            }
            do {
                return try await decode(T.self, from: responseData)
            } catch {
                throw APIError.unreadable(error)
            }
        }
    }

    func streamGet<T: Decodable>(
        _ path: String,
        as type: T.Type,
        replay: SSEReplay<T>? = nil
    ) -> AsyncThrowingStream<T, Error> {
        stream(path: path, method: "GET", body: nil, as: type, replay: replay)
    }

    func streamPost<T: Decodable, Body: Encodable>(_ path: String, body: Body, as type: T.Type) -> AsyncThrowingStream<T, Error> {
        let data = try? encoder.encode(body)
        return stream(path: path, method: "POST", body: data, as: type)
    }

    func makeURL(_ path: String) throws -> URL {
        guard path.hasPrefix("/"),
              !path.hasPrefix("//"),
              !path.hasPrefix("/\\"),
              let base = URLComponents(string: baseURL),
              let baseScheme = base.scheme?.lowercased(),
              let baseHost = base.host?.lowercased(),
              !baseHost.isEmpty,
              base.user == nil,
              base.password == nil,
              let resolved = URLComponents(string: baseURL + path),
              resolved.user == nil,
              resolved.password == nil,
              resolved.scheme?.lowercased() == baseScheme,
              resolved.host?.lowercased() == baseHost,
              resolved.port == base.port,
              let url = resolved.url
        else {
            throw APIError.invalidURL(path)
        }
        return url
    }

    func webSocketTask(_ path: String, verifyHealth: Bool = true) async throws -> URLSessionWebSocketTask {
        let httpURL = try makeURL(path)
        guard let base = URLComponents(string: baseURL),
              let baseHost = base.host?.lowercased(),
              !baseHost.isEmpty,
              var components = URLComponents(url: httpURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            throw APIError.invalidURL(path)
        }
        let expectedScheme = scheme == "https" ? "wss" : "ws"
        components.scheme = expectedScheme
        guard let url = components.url,
              let resolved = URLComponents(url: url, resolvingAgainstBaseURL: false),
              resolved.scheme?.lowercased() == expectedScheme,
              resolved.host?.lowercased() == baseHost,
              resolved.port == base.port,
              resolved.user == nil,
              resolved.password == nil
        else {
            throw APIError.invalidURL(path)
        }
        if verifyHealth {
            _ = try await getData("/health", accept: "application/json")
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(ClientPlatformHeader.mobile, forHTTPHeaderField: ClientPlatformHeader.name)
        let token = currentToken
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return streamingSession.webSocketTask(with: request)
    }

    static func sanitizedLogPath(_ path: String) -> String {
        if let end = path.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            return String(path[..<end])
        }
        return path
    }

    /// Returns a backend-relative `/path?query` when `url` shares the exact
    /// scheme, host and effective port of `baseURL` without embedded credentials.
    static func sameOriginPath(for url: URL, baseURL: String) -> String? {
        guard let base = URLComponents(string: BackendSettings.normalizeBaseURL(baseURL)),
              let baseScheme = base.scheme?.lowercased(),
              baseScheme == "http" || baseScheme == "https",
              let baseHost = base.host?.lowercased(),
              !baseHost.isEmpty,
              base.user == nil,
              base.password == nil,
              let target = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let targetScheme = target.scheme?.lowercased(),
              let targetHost = target.host?.lowercased(),
              target.user == nil,
              target.password == nil,
              targetScheme == baseScheme,
              targetHost == baseHost,
              effectivePort(scheme: targetScheme, port: target.port) == effectivePort(scheme: baseScheme, port: base.port)
        else {
            return nil
        }
        let rawPath = target.percentEncodedPath.isEmpty ? "/" : target.percentEncodedPath
        guard rawPath.hasPrefix("/"), !rawPath.hasPrefix("//"), !rawPath.hasPrefix("/\\") else {
            return nil
        }
        let basePath = base.percentEncodedPath
        let relativePath: String
        if basePath.isEmpty || basePath == "/" {
            relativePath = rawPath
        } else if rawPath == basePath {
            relativePath = "/"
        } else if rawPath.hasPrefix(basePath + "/") {
            relativePath = String(rawPath.dropFirst(basePath.count))
        } else {
            return nil
        }
        if let query = target.percentEncodedQuery, !query.isEmpty {
            return "\(relativePath)?\(query)"
        }
        return relativePath
    }

    private static func effectivePort(scheme: String, port: Int?) -> Int? {
        if let port {
            return port
        }
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    private func request<T: Decodable>(
        _ path: String, method: String, body: Data?, onResponse: ((HTTPURLResponse) -> Void)? = nil
    ) async throws -> T {
        try await withUnauthorizedRetry(path: path) {
            var request = try makeRequest(path: path, method: method, body: body)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let networkStart = Date()
            let (data, response) = try await session.backendData(for: request)
            let networkMS = apiElapsedMilliseconds(since: networkStart)
            return try await decodeResponse(
                T.self, data: data, response: response, method: method, path: path, networkMS: networkMS, onResponse: onResponse
            )
        }
    }

    private func requestFast<T: Decodable>(
        _ path: String,
        method: String,
        body: Data?,
        timeout: TimeInterval,
        retryOnStaleSocket: Bool,
        onRetry: ((Error) -> Void)?,
        onResponse: ((HTTPURLResponse) -> Void)?
    ) async throws -> T {
        try await withUnauthorizedRetry(path: path) {
            var attempt = 0
            while true {
                try Task.checkCancellation()
                var request = try makeRequest(path: path, method: method, body: body)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.timeoutInterval = timeout
                let useFreshSocket = attempt > 0
                if useFreshSocket {
                    request.setValue("close", forHTTPHeaderField: "Connection")
                }
                let targetSession: URLSession
                let ownsTargetSession: Bool
                if useFreshSocket, ownTimeout != nil {
                    targetSession = Self.makeSession { configuration in
                        configuration.httpMaximumConnectionsPerHost = 2
                        configuration.timeoutIntervalForRequest = timeout
                        configuration.timeoutIntervalForResource = timeout + 4
                    }
                    ownsTargetSession = true
                } else {
                    targetSession = voiceControlSession
                    ownsTargetSession = false
                }
                defer {
                    if ownsTargetSession {
                        targetSession.finishTasksAndInvalidate()
                    }
                }
                let networkStart = Date()
                do {
                    let (data, response) = try await Self.boundedBackendData(
                        for: request, using: targetSession, timeout: timeout
                    )
                    let networkMS = apiElapsedMilliseconds(since: networkStart)
                    return try await decodeResponse(
                        T.self, data: data, response: response, method: method, path: path, networkMS: networkMS, onResponse: onResponse
                    )
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        throw CancellationError()
                    }
                    if retryOnStaleSocket, attempt == 0, Self.isRetryableStaleSocketError(error) {
                        attempt += 1
                        onRetry?(error)
                        continue
                    }
                    throw error
                }
            }
        }
    }

    private func decodeResponse<T: Decodable>(
        _ type: T.Type,
        data: Data,
        response: URLResponse,
        method: String,
        path: String,
        networkMS: Int,
        onResponse: ((HTTPURLResponse) -> Void)?
    ) async throws -> T {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        onResponse?(http)
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, message: errorMessage(from: data, response: http))
        }
        do {
            let decodeStart = Date()
            let decoded = try await decode(type, from: data)
            let decodeMS = apiElapsedMilliseconds(since: decodeStart)
            let loggedPath = Self.sanitizedLogPath(path)
            apiPerformanceLog.info(
                "api_request method=\(method, privacy: .public) path=\(loggedPath, privacy: .private) status=\(http.statusCode, privacy: .public) bytes=\(data.count, privacy: .public) network_ms=\(networkMS, privacy: .public) decode_ms=\(decodeMS, privacy: .public)"
            )
            return decoded
        } catch {
            throw APIError.unreadable(error)
        }
    }

    private static func isRetryableStaleSocketError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost:
            return true
        default:
            return false
        }
    }

    private static func boundedBackendData(
        for request: URLRequest,
        using session: URLSession,
        timeout: TimeInterval
    ) async throws -> (Data, URLResponse) {
        let limit = Duration.seconds(max(0.05, timeout))
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask {
                try await session.backendData(for: request)
            }
            group.addTask {
                try await Task.sleep(for: limit)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw CancellationError()
            }
            return result
        }
    }

    private static func isAuthLifecyclePath(_ path: String) -> Bool {
        switch sanitizedLogPath(path) {
        case "/v1/auth/refresh", "/v1/auth/exchange", "/v1/auth/logout":
            return true
        default:
            return false
        }
    }

    private func refreshTokenAfterUnauthorized(for path: String, sentToken: String) async -> Bool {
        guard let sessionRefresher, !sentToken.isEmpty, !Self.isAuthLifecyclePath(path) else {
            return false
        }
        let liveToken = currentToken
        if !liveToken.isEmpty && liveToken != sentToken {
            return true
        }
        if case let .refreshed(newToken) = await sessionRefresher(sentToken), !newToken.isEmpty {
            updateToken(newToken)
            return true
        }
        return false
    }

    private func withUnauthorizedRetry<Value>(
        path: String,
        includeCredentials: Bool = true,
        operation: () async throws -> Value
    ) async throws -> Value {
        let sentToken = includeCredentials ? currentToken : ""
        do {
            return try await operation()
        } catch let error as APIError {
            if case .http(status: 401, _) = error,
               includeCredentials,
               await refreshTokenAfterUnauthorized(for: path, sentToken: sentToken) {
                return try await operation()
            }
            throw error
        }
    }

    private func stream<T: Decodable>(
        path: String,
        method: String,
        body: Data?,
        as type: T.Type,
        replay: SSEReplay<T>? = nil
    ) -> AsyncThrowingStream<T, Error> {
        let session = streamingSession
        do {
            _ = try makeURL(path)
        } catch {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: error)
            }
        }

        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let decoder = JSONDecoder()
                do {
                    var streamBytes: URLSession.AsyncBytes?
                    for attempt in 0..<2 {
                        let (sentToken, request) = try await MainActor.run {
                            let token = self.currentToken
                            var req = try self.makeRequest(path: path, method: method, body: body, accept: "text/event-stream")
                            if let replay {
                                req.setValue(String(replay.afterSeq), forHTTPHeaderField: "Last-Event-ID")
                            }
                            return (token, req)
                        }
                        let (bytes, response) = try await session.backendBytes(for: request)
                        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
                        if http.statusCode == 401, attempt == 0,
                           await self.refreshTokenAfterUnauthorized(for: path, sentToken: sentToken) {
                            continue
                        }
                        guard (200..<300).contains(http.statusCode) else {
                            var detail = "\(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))"
                            for try await line in bytes.lines {
                                if let payload = sseDataPayload(from: line) {
                                    detail = payload
                                    break
                                }
                                if !line.isEmpty {
                                    detail = line
                                    break
                                }
                            }
                            throw APIError.http(status: http.statusCode, message: namedError(in: Data(detail.utf8)) ?? detail)
                        }
                        streamBytes = bytes
                        break
                    }
                    guard let bytes = streamBytes else { throw APIError.invalidResponse }

                    if let replay {
                        var frame = SSEFrame()
                        var lastSequence = replay.afterSeq
                        for try await byte in bytes {
                            if Task.isCancelled { break }
                            guard let message = try frame.consume(byte), message.id > lastSequence else { continue }
                            let event = try decoder.decode(T.self, from: Data(message.data.utf8))
                            guard replay.sequence(event) == message.id else { throw APIError.invalidResponse }
                            continuation.yield(event)
                            lastSequence = message.id
                        }
                        continuation.finish()
                        return
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard let payload = sseDataPayload(from: line),
                              let event = try? decoder.decode(T.self, from: Data(payload.utf8))
                        else { continue }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) async throws -> T {
        if data.count < Self.backgroundDecodeThreshold {
            return try decoder.decode(type, from: data)
        }
        return try await Self.decodeInBackground(type, from: data)
    }

    private static func decodeInBackground<T: Decodable>(_ type: T.Type, from data: Data) async throws -> T {
        let job = JSONDecodeJob(type: type, data: data)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try JSONDecoder().decode(job.type, from: job.data))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func makeRequest(path: String, method: String, body: Data? = nil, accept: String = "application/json") throws -> URLRequest {
        var request = URLRequest(url: try makeURL(path))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(ClientPlatformHeader.mobile, forHTTPHeaderField: ClientPlatformHeader.name)
        let token = currentToken
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private static func multipartBody(
        boundary: String,
        fieldName: String,
        fileName: String,
        mimeType: String,
        data: Data
    ) -> Data {
        var body = Data()
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(fileName.escapedMultipartValue)\"\r\n")
        body.append("Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n")
        return body
    }

    private func errorMessage(from data: Data, response: HTTPURLResponse) -> String {
        namedError(in: data) ?? "\(response.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: response.statusCode))"
    }
}

/// Extracts the payload from an SSE `data:` line, accepting both `data: ...`
/// and `data:...` per the WHATWG EventSource specification.
nonisolated func sseDataPayload(from line: String) -> String? {
    guard line.hasPrefix("data:") else { return nil }
    var payload = String(line.dropFirst(5))
    if payload.hasPrefix(" ") {
        payload.removeFirst()
    }
    return payload
}

/// The message a JSON error body names, as desktop reads it.
nonisolated private func namedError(in data: Data) -> String? {
    guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let error = body["error"] as? String,
          !error.isEmpty
    else { return nil }
    return error
}

private struct JSONDecodeJob<T: Decodable>: @unchecked Sendable {
    var type: T.Type
    var data: Data
}

private func apiElapsedMilliseconds(since start: Date) -> Int {
    max(0, Int(Date().timeIntervalSince(start) * 1_000))
}

private extension Data {
    mutating func append(_ string: String) {
        append(Data(string.utf8))
    }
}

private extension String {
    var escapedMultipartValue: String {
        replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }
}
