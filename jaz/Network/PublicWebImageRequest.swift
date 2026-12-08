import Darwin
import Foundation

/// Validates the destination before URLSession starts a public image request
/// and before it follows any redirect. Backend images use their own transport.
nonisolated final class PublicWebImageRequest: NSObject, URLSessionTaskDelegate, Sendable {
    typealias HostCheck = @Sendable (String) async -> Bool

    private static let maximumBytes = 16 * 1_024 * 1_024
    private static let dnsQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()
    private let session: URLSession
    private let hostCheck: HostCheck

    init(
        session: URLSession? = nil,
        hostCheck: @escaping HostCheck = PublicWebImageRequest.resolvesOnlyToPublicAddresses
    ) {
        self.session = session ?? Self.makeSession()
        self.hostCheck = hostCheck
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 12
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }

    func fetch(_ url: URL) async -> Data? {
        guard await allows(url), !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: self)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  http.expectedContentLength <= Int64(Self.maximumBytes)
            else {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Self.maximumBytes else {
                    bytes.task.cancel()
                    return nil
                }
                data.append(byte)
            }
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        Task {
            guard let url = request.url, await allows(url) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    private func allows(_ url: URL) async -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              var host = components.encodedHost?.lowercased(),
              !host.isEmpty
        else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !name.contains("%"),
              name.contains(".") || name.contains(":"),
              !name.hasSuffix(".localhost"),
              !name.hasSuffix(".local"),
              !name.hasSuffix(".home.arpa"),
              name != "home.arpa"
        else { return false }
        return await hostCheck(host)
    }

    static func resolvesOnlyToPublicAddresses(_ host: String) async -> Bool {
        // POSIX resolution also recognizes abbreviated IPv4 and numeric forms.
        // Keep the blocking lookup off the cooperative executor.
        await withCheckedContinuation { continuation in
            dnsQueue.addOperation {
                continuation.resume(returning: checkAddresses(for: host))
            }
        }
    }

    private static func checkAddresses(for host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &head) == 0, let head else { return false }
        defer { freeaddrinfo(head) }

        for entry in sequence(first: head, next: { $0.pointee.ai_next }) {
            guard let address = entry.pointee.ai_addr, isPublic(address) else { return false }
        }
        return true
    }

    private static func isPublic(_ address: UnsafePointer<sockaddr>) -> Bool {
        switch Int32(address.pointee.sa_family) {
        case AF_INET:
            let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            return withUnsafeBytes(of: ipv4) { bytes in
                switch (bytes[0], bytes[1], bytes[2]) {
                case (0, _, _), (10, _, _), (127, _, _), (224...255, _, _),
                     (100, 64...127, _), (169, 254, _), (172, 16...31, _), (192, 168, _),
                     (192, 0, 0), (192, 0, 2), (192, 88, 99), (198, 18...19, _), (198, 51, 100), (203, 0, 113):
                    return false
                default:
                    return true
                }
            }
        case AF_INET6:
            let ipv6 = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            return withUnsafeBytes(of: ipv6) { bytes in
                // Accept global unicast and exclude special-use assignments
                // within it, including transition addresses and documentation.
                guard bytes[0] & 0xE0 == 0x20 else { return false }
                let prefix = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
                switch prefix {
                case 0x2001:
                    return bytes[2] >= 2 && !(bytes[2] == 0x0D && bytes[3] == 0xB8)
                case 0x2002:
                    return false
                case 0x3FFF:
                    return bytes[2] >= 0x10
                default:
                    return true
                }
            }
        default:
            return false
        }
    }
}
