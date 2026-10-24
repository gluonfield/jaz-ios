import Foundation

struct BackendConnection: Hashable, Sendable {
    var url: String
    var key: String
}

@MainActor
@Observable
final class BackendSettings {
    private let defaults: UserDefaults
    private let baseURLKey = "jaz.backendUrl"
    private let keychainService = "jaz.backendAuth"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func storedBaseURL() -> String? {
        defaults.string(forKey: baseURLKey)
    }

    func setBaseURL(_ url: String) {
        defaults.set(Self.normalizeBaseURL(url), forKey: baseURLKey)
    }

    func clearBaseURL() {
        defaults.removeObject(forKey: baseURLKey)
    }

    func token(for baseURL: String) -> String {
        KeychainStore.read(service: keychainService, account: Self.normalizeBaseURL(baseURL)) ?? ""
    }

    func setToken(_ token: String?, for baseURL: String) {
        let account = Self.normalizeBaseURL(baseURL)
        let value = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty {
            KeychainStore.delete(service: keychainService, account: account)
        } else {
            KeychainStore.write(value, service: keychainService, account: account)
        }
    }

    static func isSecureConnection(_ raw: String) -> Bool {
        guard let endpoint = URL(string: raw) else { return false }
        return endpoint.scheme == "https" || (endpoint.scheme == "http" &&
            ["localhost", "127.0.0.1", "::1"].contains(endpoint.host ?? ""))
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.lowercased().hasPrefix("http://") &&
            !trimmed.lowercased().hasPrefix("https://") {
            let local = trimmed.hasPrefix("localhost") || trimmed.hasPrefix("127.0.0.1") || trimmed.hasPrefix("[::1]")
            trimmed = (local ? "http://" : "https://") + trimmed
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme,
              let host = components.host
        else { return trimmed }
        var origin = "\(scheme)://\(host)"
        if let port = components.port {
            origin += ":\(port)"
        }
        return origin
    }

    static func parseConnectURL(_ raw: String) -> BackendConnection {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return BackendConnection(url: "", key: "") }
        if !trimmed.lowercased().hasPrefix("http://") &&
            !trimmed.lowercased().hasPrefix("https://") {
            let local = trimmed.hasPrefix("localhost") || trimmed.hasPrefix("127.0.0.1") || trimmed.hasPrefix("[::1]")
            trimmed = (local ? "http://" : "https://") + trimmed
        }
        guard var components = URLComponents(string: trimmed) else {
            return BackendConnection(url: normalizeBaseURL(raw), key: "")
        }
        let key = extractKey(from: components)
        components.queryItems = nil
        components.fragment = nil
        components.path = ""
        return BackendConnection(url: normalizeBaseURL(components.string ?? raw), key: key)
    }

    private static func extractKey(from components: URLComponents) -> String {
        if let key = extractKey(fromQueryItems: components.queryItems) {
            return key
        }

        guard var fragment = components.percentEncodedFragment?.trimmingCharacters(in: .whitespacesAndNewlines),
              !fragment.isEmpty
        else { return "" }

        if let queryStart = fragment.firstIndex(of: "?") {
            fragment = String(fragment[fragment.index(after: queryStart)...])
        } else if fragment.hasPrefix("#") || fragment.hasPrefix("?") {
            fragment.removeFirst()
        }

        var fragmentComponents = URLComponents()
        fragmentComponents.percentEncodedQuery = fragment
        return extractKey(fromQueryItems: fragmentComponents.queryItems) ?? ""
    }

    private static func extractKey(fromQueryItems queryItems: [URLQueryItem]?) -> String? {
        let key = queryItems?
            .first(where: { $0.name == "key" })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }
}

@MainActor
@Observable
final class AppPreferences {
    static let newSessionDraftKey = "newSession.prompt"

    private let defaults: UserDefaults
    private let explicitAgentKey = "jaz.newSession.explicitAgent"
    private let legacyLastAgentKey = "jaz.lastAgent"
    private let lastProjectPathKey = "jaz.lastProjectPath"
    private let draftPrefix = "jaz.draft."
    private let draftTokenPrefix = "jaz.draftTokens."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var explicitAgent: String {
        get { defaults.string(forKey: explicitAgentKey) ?? defaults.string(forKey: legacyLastAgentKey) ?? "" }
        set {
            let value = newValue.trimmed
            if value.isEmpty {
                defaults.removeObject(forKey: explicitAgentKey)
                defaults.removeObject(forKey: legacyLastAgentKey)
            } else {
                defaults.set(value, forKey: explicitAgentKey)
            }
        }
    }

    var lastProjectPath: String {
        get { defaults.string(forKey: lastProjectPathKey) ?? "" }
        set { defaults.set(newValue, forKey: lastProjectPathKey) }
    }

    func draft(for key: String) -> String {
        defaults.string(forKey: draftPrefix + key) ?? ""
    }

    func composerDraft(for key: String) -> ComposerDraft {
        let text = draft(for: key)
        guard !text.trimmed.isEmpty else {
            return ComposerDraft(text: "", tokens: [:])
        }
        return ComposerDraft(
            text: text,
            tokens: draftTokens(for: key).filter { display, _ in
                text.contains(display)
            }
        )
    }

    func setDraft(_ value: String, for key: String) {
        let storageKey = draftPrefix + key
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.removeObject(forKey: storageKey)
            defaults.removeObject(forKey: draftTokenPrefix + key)
        } else {
            defaults.set(value, forKey: storageKey)
        }
    }

    func setDraft(_ draft: ComposerDraft, for key: String) {
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            setDraft("", for: key)
            return
        }

        defaults.set(draft.text, forKey: draftPrefix + key)
        let tokens = draft.tokens.filter { display, _ in
            draft.text.contains(display)
        }
        guard !tokens.isEmpty,
              let data = try? JSONEncoder().encode(tokens)
        else {
            defaults.removeObject(forKey: draftTokenPrefix + key)
            return
        }
        defaults.set(data, forKey: draftTokenPrefix + key)
    }

    private func draftTokens(for key: String) -> [String: InlineMentionToken] {
        guard let data = defaults.data(forKey: draftTokenPrefix + key),
              let tokens = try? JSONDecoder().decode([String: InlineMentionToken].self, from: data)
        else { return [:] }
        return tokens
    }
}

struct ComposerDraft: Hashable, Sendable {
    var text: String
    var tokens: [String: InlineMentionToken]
}
