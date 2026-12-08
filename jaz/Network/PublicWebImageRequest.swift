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
    private let hostCheck: HostCheck

    init(hostCheck: @escaping HostCheck = PublicWebImageRequest.resolvesOnlyToPublicAddresses) {
        self.hostCheck = hostCheck
    }

    func fetch(_ url: URL, session: URLSession) async -> Data? {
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
            completionHandler(await redirectRequest(request))
        }
    }

    func redirectRequest(_ request: URLRequest) async -> URLRequest? {
        guard let url = request.url, await allows(url), !Task.isCancelled else { return nil }
        return request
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
            let value = UInt32(bigEndian: ipv4.s_addr)
            let first = value >> 24
            let second = (value >> 16) & 255
            let prefix = value >> 8
            return first != 0 && first != 10 && first != 127 && first < 224 &&
                !(first == 100 && (64...127).contains(second)) &&
                !(first == 169 && second == 254) &&
                !(first == 172 && (16...31).contains(second)) &&
                !(first == 192 && second == 168) &&
                !(first == 198 && (18...19).contains(second)) &&
                ![0xC00000, 0xC00002, 0xC05863, 0xC63364, 0xCB0071].contains(prefix)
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
