import Foundation

struct BackendConnection: Hashable, Sendable {
    var url: String
    var key: String
    var label: String? = nil
}

struct SavedEndpoint: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var url: String
    var label: String
    var mode: ServerMode
    var lastConnectedAt: Date?
    var orgName: String? = nil
    var userEmail: String? = nil
    var userRole: String? = nil
    var orgID: String? = nil
    var userID: String? = nil
    var capabilities: HealthResponse.Capabilities? = nil
}

@MainActor
@Observable
final class BackendSettings {
    let shortcutBotCache: ShortcutBotCache
    private let defaults: UserDefaults
    private let baseURLKey = "jaz.backendUrl"
    private let savedEndpointsKey = "jaz.savedEndpoints"
    private static let primaryVoiceBotKey = "jaz.primaryVoiceBot"
    private static let cachedVoiceSettingsKey = "jaz.cachedVoiceSettings"
    private let keychainService = "jaz.backendAuth"
    private let refreshKeychainService = "jaz.backendRefreshAuth"

    private(set) var savedEndpoints: [SavedEndpoint] = []
    private var savedVoiceBot: SavedVoiceBot?
    private var savedVoiceSettings: [String: LiveVoiceSettings] = [:]

    var cloudEndpoints: [SavedEndpoint] {
        savedEndpoints.filter { $0.mode == .cloud }
    }

    var cloudEndpoint: SavedEndpoint? {
        cloudEndpoints.first { $0.url == storedBaseURL() } ?? cloudEndpoints.first
    }

    var localEndpoints: [SavedEndpoint] {
        savedEndpoints.filter { $0.mode == .local }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcutBotCache = ShortcutBotCache(defaults: defaults)
        if let data = defaults.data(forKey: Self.primaryVoiceBotKey) {
            savedVoiceBot = try? JSONDecoder().decode(SavedVoiceBot.self, from: data)
        }
        if let data = defaults.data(forKey: Self.cachedVoiceSettingsKey),
           let decoded = try? JSONDecoder().decode([String: LiveVoiceSettings].self, from: data) {
            savedVoiceSettings = decoded
        }
        savedEndpoints = loadEndpoints()
        if let legacy = storedBaseURL(), !legacy.isEmpty {
            let normalized = Self.normalizeBaseURL(legacy)
            if !savedEndpoints.contains(where: { $0.url == normalized }) {
                savedEndpoints.append(SavedEndpoint(
                    id: normalized,
                    url: normalized,
                    label: Self.defaultLabel(for: normalized),
                    mode: .local,
                    lastConnectedAt: nil
                ))
                persistEndpoints()
            }
        }
    }

    func storedBaseURL() -> String? {
        defaults.string(forKey: baseURLKey)
    }

    func setBaseURL(_ url: String) {
        let endpoint = Self.normalizeBaseURL(url)
        if let savedVoiceBot, savedVoiceBot.endpoint != endpoint {
            storeVoiceBot(nil)
        }
        defaults.set(endpoint, forKey: baseURLKey)
    }

    func clearBaseURL() {
        defaults.removeObject(forKey: baseURLKey)
        storeVoiceBot(nil)
    }

    func tokenReadResult(for baseURL: String) -> KeychainStore.ReadResult {
        KeychainStore.readResult(service: keychainService, account: Self.normalizeBaseURL(baseURL))
    }

    func token(for baseURL: String) -> String {
        tokenReadResult(for: baseURL).value ?? ""
    }

    func hasToken(for baseURL: String) -> Bool {
        !token(for: baseURL).isEmpty
    }

    func refreshTokenReadResult(for baseURL: String) -> KeychainStore.ReadResult {
        KeychainStore.readResult(service: refreshKeychainService, account: Self.normalizeBaseURL(baseURL))
    }

    func refreshToken(for baseURL: String) -> String {
        refreshTokenReadResult(for: baseURL).value ?? ""
    }

    func hasRefreshToken(for baseURL: String) -> Bool {
        !refreshToken(for: baseURL).isEmpty
    }

    func setToken(_ token: String?, for baseURL: String) {
        let account = Self.normalizeBaseURL(baseURL)
        let value = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let changed = value != self.token(for: account)
        if value.isEmpty || changed {
            shortcutBotCache.remove(account)
            rememberVoiceSettings(nil, for: account)
        }
        if changed, savedVoiceBot?.endpoint == account {
            storeVoiceBot(nil)
        }
        if value.isEmpty {
            KeychainStore.delete(service: keychainService, account: account)
        } else {
            KeychainStore.write(value, service: keychainService, account: account)
        }
    }

    func setRefreshToken(_ refreshToken: String?, for baseURL: String) {
        let account = Self.normalizeBaseURL(baseURL)
        let value = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty {
            KeychainStore.delete(service: refreshKeychainService, account: account)
        } else {
            KeychainStore.write(value, service: refreshKeychainService, account: account)
        }
    }

    /// Persists the refresh token before the access token so a crash mid-rotation
    /// never leaves a rotated access token paired with a stale refresh token.
    func setCredentials(token: String?, refreshToken: String?, for baseURL: String) {
        setRefreshToken(refreshToken, for: baseURL)
        setToken(token, for: baseURL)
    }

    /// Rotates a live session's credentials in place without clearing cached
    /// workspace metadata (primary voice bot, voice settings, shortcut bots).
    func rotateCredentials(token: String, refreshToken: String?, for baseURL: String) {
        let account = Self.normalizeBaseURL(baseURL)
        let accessValue = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessValue.isEmpty else { return }
        if let refreshToken {
            setRefreshToken(refreshToken, for: account)
        }
        KeychainStore.write(accessValue, service: keychainService, account: account)
    }

    private struct SavedVoiceBot: Codable, Equatable {
        let endpoint: String
        let bot: VoiceBot
    }

    func cachedPrimaryVoiceBot(for endpoint: String) -> VoiceBot? {
        guard savedVoiceBot?.endpoint == endpoint else { return nil }
        return savedVoiceBot?.bot
    }

    func rememberPrimaryVoiceBot(_ bot: VoiceBot?, for endpoint: String) {
        if let bot {
            storeVoiceBot(SavedVoiceBot(endpoint: endpoint, bot: bot))
        } else if savedVoiceBot?.endpoint == endpoint {
            storeVoiceBot(nil)
        }
    }

    private func storeVoiceBot(_ value: SavedVoiceBot?) {
        guard savedVoiceBot != value else { return }
        savedVoiceBot = value
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.primaryVoiceBotKey)
    }

    func cachedVoiceSettings(for endpoint: String) -> LiveVoiceSettings? {
        let normalized = Self.normalizeBaseURL(endpoint)
        return savedVoiceSettings[normalized]
    }

    func rememberVoiceSettings(_ value: LiveVoiceSettings?, for endpoint: String) {
        let normalized = Self.normalizeBaseURL(endpoint)
        guard !normalized.isEmpty else { return }
        if let value {
            guard savedVoiceSettings[normalized] != value else { return }
            savedVoiceSettings[normalized] = value
        } else {
            guard savedVoiceSettings.removeValue(forKey: normalized) != nil else { return }
        }
        persistVoiceSettings()
    }

    private func persistVoiceSettings() {
        if savedVoiceSettings.isEmpty {
            defaults.removeObject(forKey: Self.cachedVoiceSettingsKey)
        } else if let data = try? JSONEncoder().encode(savedVoiceSettings) {
            defaults.set(data, forKey: Self.cachedVoiceSettingsKey)
        }
    }

    func endpoint(for url: String) -> SavedEndpoint? {
        let normalized = Self.normalizeBaseURL(url)
        return savedEndpoints.first { $0.url == normalized }
    }

    @discardableResult
    func upsertEndpoint(
        url: String,
        label: String? = nil,
        mode: ServerMode,
        lastConnectedAt: Date? = nil,
        orgName: String? = nil,
        userEmail: String? = nil,
        userRole: String? = nil,
        orgID: String? = nil,
        userID: String? = nil,
        capabilities: HealthResponse.Capabilities? = nil
    ) -> SavedEndpoint {
        let normalized = Self.normalizeBaseURL(url)
        let customLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedOrg = orgName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEmail = userEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRole = userRole?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedOrgID = orgID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUserID = userID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = savedEndpoints.first { $0.url == normalized }
        let userChanged = (existing?.userEmail != nil && normalizedEmail != nil && existing?.userEmail != normalizedEmail)
            || (existing?.userID != nil && normalizedUserID != nil && existing?.userID != normalizedUserID)
            || (existing?.orgID != nil && normalizedOrgID != nil && existing?.orgID != normalizedOrgID)
        if let existing, existing.mode != mode || userChanged {
            shortcutBotCache.remove(normalized)
            rememberVoiceSettings(nil, for: normalized)
        }
        let resolvedOrg = normalizedOrg?.isEmpty == false ? normalizedOrg : existing?.orgName
        let resolvedEmail = normalizedEmail?.isEmpty == false ? normalizedEmail : existing?.userEmail
        let resolvedRole = normalizedRole?.isEmpty == false ? normalizedRole : existing?.userRole
        let resolvedOrgID = normalizedOrgID?.isEmpty == false ? normalizedOrgID : existing?.orgID
        let resolvedUserID = normalizedUserID?.isEmpty == false ? normalizedUserID : existing?.userID
        let resolvedCapabilities = capabilities ?? (existing?.mode == mode ? existing?.capabilities : nil)
        let defaultHostLabel = Self.defaultLabel(for: normalized)
        let resolvedLabel: String
        if let customLabel, !customLabel.isEmpty {
            resolvedLabel = customLabel
        } else if let existing, !existing.label.isEmpty, existing.label != defaultHostLabel {
            resolvedLabel = existing.label
        } else if mode == .cloud, let resolvedOrg, !resolvedOrg.isEmpty {
            resolvedLabel = resolvedOrg
        } else if let existing, !existing.label.isEmpty {
            resolvedLabel = existing.label
        } else {
            resolvedLabel = defaultHostLabel
        }
        let endpoint = SavedEndpoint(
            id: normalized,
            url: normalized,
            label: resolvedLabel,
            mode: mode,
            lastConnectedAt: lastConnectedAt ?? existing?.lastConnectedAt,
            orgName: mode == .cloud ? resolvedOrg : nil,
            userEmail: mode == .cloud ? resolvedEmail : nil,
            userRole: mode == .cloud ? resolvedRole : nil,
            orgID: mode == .cloud ? resolvedOrgID : nil,
            userID: mode == .cloud ? resolvedUserID : nil,
            capabilities: resolvedCapabilities
        )
        savedEndpoints.removeAll { $0.url == normalized }
        savedEndpoints.append(endpoint)
        sortEndpoints()
        persistEndpoints()
        return endpoint
    }

    func renameEndpoint(url: String, label: String) {
        let normalized = Self.normalizeBaseURL(url)
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = savedEndpoints.firstIndex(where: { $0.url == normalized }) else { return }
        savedEndpoints[index].label = trimmed.isEmpty ? Self.defaultLabel(for: normalized) : trimmed
        sortEndpoints()
        persistEndpoints()
    }

    func removeEndpoint(url: String) {
        let normalized = Self.normalizeBaseURL(url)
        rememberPrimaryVoiceBot(nil, for: normalized)
        rememberVoiceSettings(nil, for: normalized)
        savedEndpoints.removeAll { $0.url == normalized }
        persistEndpoints()
        setCredentials(token: nil, refreshToken: nil, for: normalized)
        if storedBaseURL() == normalized {
            clearBaseURL()
        }
    }

    static func defaultLabel(for rawURL: String) -> String {
        let normalized = normalizeBaseURL(rawURL)
        guard let components = URLComponents(string: normalized),
              let host = components.host
        else { return normalized }
        if isLoopback(host) {
            return "Local Jaz"
        }
        return host
    }

    static func isSecureConnection(_ raw: String) -> Bool {
        guard let endpoint = URL(string: raw), endpoint.host != nil else { return false }
        return endpoint.scheme == "https" || (endpoint.scheme == "http" && isLoopback(endpoint.host))
    }

    nonisolated static func normalizeBaseURL(_ raw: String) -> String {
        guard let components = connectionComponents(raw),
              let scheme = components.scheme,
              let host = components.host
        else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = components.port
        return origin.string ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseConnectDeepLink(_ url: URL) -> BackendConnection? {
        guard url.scheme?.lowercased() == "jaz",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "connect",
              let rawTarget = components.queryItems?
                .first(where: { $0.name == "url" })?
                .value?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTarget.isEmpty
        else { return nil }

        let inner = parseConnectURL(rawTarget)
        let outerKey = extractKey(fromQueryItems: components.queryItems) ?? ""
        let label = components.queryItems?
            .first(where: { $0.name == "label" })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return BackendConnection(
            url: inner.url,
            key: inner.key.isEmpty ? outerKey : inner.key,
            label: label?.isEmpty == false ? label : inner.label
        )
    }

    static func parseConnectURL(_ raw: String) -> BackendConnection {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("jaz://"),
           let url = URL(string: trimmed),
           let deepLink = parseConnectDeepLink(url) {
            return deepLink
        }
        let key = connectionComponents(trimmed).map(extractKey) ?? ""
        return BackendConnection(url: normalizeBaseURL(trimmed), key: key)
    }

    private func loadEndpoints() -> [SavedEndpoint] {
        guard let data = defaults.data(forKey: savedEndpointsKey),
              let decoded = try? JSONDecoder().decode([SavedEndpoint].self, from: data)
        else { return [] }
        return sorted(decoded)
    }

    private func persistEndpoints() {
        guard let data = try? JSONEncoder().encode(savedEndpoints) else { return }
        defaults.set(data, forKey: savedEndpointsKey)
    }

    private func sortEndpoints() {
        savedEndpoints = sorted(savedEndpoints)
    }

    private func sorted(_ endpoints: [SavedEndpoint]) -> [SavedEndpoint] {
        endpoints.sorted { lhs, rhs in
            switch (lhs.lastConnectedAt, rhs.lastConnectedAt) {
            case let (l?, r?) where l != r:
                return l > r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
            }
        }
    }

    nonisolated private static func connectionComponents(_ raw: String) -> URLComponents? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            return nil
        }
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            let host = URL(string: "https://" + value)?.host
            value = (isLoopback(host) ? "http://" : "https://") + value
        }
        return URLComponents(string: value)
    }

    nonisolated private static func isLoopback(_ host: String?) -> Bool {
        guard let host else {
            return false
        }
        return ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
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
            .first(where: { $0.name == "key" || $0.name == "token" })?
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
