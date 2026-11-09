import Foundation
import Observation
import WebKit

@MainActor
@Observable
final class TeleportAuthentication {
    static let shared = TeleportAuthentication()

    struct Challenge: Identifiable {
        let id = UUID()
        let origin: URL
    }

    private(set) var challenge: Challenge?
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var revisions: [String: Int] = [:]
    private var clearing: Task<Void, Never>?
    private var cancelledOrigins: Set<String> = []
    private let cookies = HTTPCookieStorage.shared
    private let keychainService = "jaz.teleportSession"
    private var restoredOrigins: Set<String> = []

    func prepare(for url: URL) async -> Int {
        await clearing?.value
        restore(for: url)
        return revisions[BackendSettings.normalizeBaseURL(url.absoluteString), default: 0]
    }

    private func restore(for url: URL) {
        let origin = BackendSettings.normalizeBaseURL(url.absoluteString)
        guard restoredOrigins.insert(origin).inserted, url.scheme == "https",
              let stored = KeychainStore.read(service: keychainService, account: origin),
              let values = try? JSONDecoder().decode([String: String].self, from: Data(stored.utf8)),
              let host = url.host
        else { return }
        for (name, value) in values {
            if let cookie = HTTPCookie(properties: [.name: name, .value: value, .domain: host, .path: "/", .secure: "TRUE"]),
               Self.isAppCookie(cookie, for: url) {
                cookies.setCookie(cookie)
            }
        }
    }

    func authenticate(origin: URL, revision: Int) async throws {
        guard let origin = URL(string: BackendSettings.normalizeBaseURL(origin.absoluteString)) else {
            throw URLError(.badURL)
        }
        guard !cancelledOrigins.contains(origin.absoluteString) else { throw URLError(.userCancelledAuthentication) }
        if revisions[origin.absoluteString, default: 0] != revision { return }
        if let challenge, challenge.origin != origin { throw URLError(.userAuthenticationRequired) }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                waiters[waiterID] = continuation
                if challenge == nil { challenge = Challenge(origin: origin) }
            }
        } onCancel: {
            Task { @MainActor in
                self.waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
                if self.waiters.isEmpty { self.challenge = nil }
            }
        }
    }

    func complete(_ id: UUID, browserCookies: [HTTPCookie]) -> Bool {
        guard let challenge, challenge.id == id else { return false }
        let scoped = browserCookies.filter { Self.isAppCookie($0, for: challenge.origin) }
        guard scoped.contains(where: { $0.name == "__Host-grv_app_session" && !$0.value.isEmpty }) else { return false }
        for cookie in scoped { cookies.setCookie(cookie) }
        let values = Dictionary(uniqueKeysWithValues: scoped.map { ($0.name, $0.value) })
        if let data = try? JSONEncoder().encode(values), let value = String(data: data, encoding: .utf8) {
            KeychainStore.write(value, service: keychainService, account: challenge.origin.absoluteString)
        }
        revisions[challenge.origin.absoluteString, default: 0] += 1
        finish(.success(()))
        return true
    }

    func cancel(for origin: String? = nil) {
        if let origin { cancelledOrigins.insert(origin) }
        if let challenge { cancelledOrigins.insert(challenge.origin.absoluteString) }
        finish(.failure(URLError(.userCancelledAuthentication)))
    }

    func allowLogin(for origin: String) {
        cancelledOrigins.remove(origin)
    }

    func clear(for origin: String) {
        cancel(for: origin)
        KeychainStore.delete(service: keychainService, account: origin)
        restoredOrigins.remove(origin)
        guard let url = URL(string: origin) else { return }
        for cookie in cookies.cookies(for: url) ?? [] where Self.isAppCookie(cookie, for: url) {
            cookies.deleteCookie(cookie)
        }
        let previous = clearing
        clearing = Task {
            await previous?.value
            let store = WKWebsiteDataStore.default().httpCookieStore
            for cookie in await store.allCookies() where Self.isAppCookie(cookie, for: url) {
                await store.deleteCookie(cookie)
            }
        }
    }

    static func isAppCookie(_ cookie: HTTPCookie, for origin: URL) -> Bool {
        ["__Host-grv_app_session", "__Host-grv_app_session_subject"].contains(cookie.name)
            && cookie.domain.lowercased() == origin.host?.lowercased() && cookie.path == "/" && cookie.isSecure
            && (cookie.expiresDate.map { $0 > Date() } ?? true)
    }

    private func finish(_ result: Result<Void, Error>) {
        challenge = nil
        let pending = waiters
        waiters.removeAll()
        for waiter in pending.values { waiter.resume(with: result) }
    }
}
