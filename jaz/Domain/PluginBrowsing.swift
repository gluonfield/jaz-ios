import Foundation

extension Plugin {
    /// Whether the marketplace lists it as connected: an account is linked, or
    /// a plugin with none to link is ready to use.
    var isConnected: Bool {
        auth?.connected ?? (installed != false && enabled != false && origin != "builtin" && !needsConfig)
    }

    /// Whether signing in would link an account.
    var canConnect: Bool {
        guard let auth, !auth.isUnavailable, !auth.connected || auth.multiAccount == true else { return false }
        return ["oauth", "session", "mcp_oauth", "mcp_connection"].contains(auth.kind)
    }

    /// Whether the server can remove it. A plugin that is only a remote
    /// sign-in goes with its last account.
    var isRemovable: Bool {
        installed != false && origin != "builtin" &&
            (auth == nil || skills?.isEmpty == false || views?.isEmpty == false)
    }

    var accounts: [Account] { auth?.accounts ?? [] }

    /// The linked accounts by name, or what the plugin is for.
    var summary: String? {
        let names = accounts.compactMap(\.name)
        return names.isEmpty ? description?.nilIfEmpty : names.joined(separator: ", ")
    }

    var categoryTitle: String {
        guard let category = category?.trimmed.nilIfEmpty else { return "Other" }
        if ["ai", "crm"].contains(category.lowercased()) { return category.uppercased() }
        return category.replacing(/[_-]+/, with: " ").capitalized
    }

    fileprivate func matches(_ terms: [Substring]) -> Bool {
        let text = ([id, displayName, description ?? "", author ?? "", categoryTitle]
            + (keywords ?? []) + (skills ?? []).map(\.name)).joined(separator: " ")
        return terms.allSatisfy { text.localizedStandardContains($0) }
    }
}

extension Plugin.Auth {
    /// Whether the server can't take a sign-in from this phone.
    var isUnavailable: Bool { status == "local_sign_in_required" || status == "unavailable" }
}

extension Plugin.Account {
    /// What a person knows the account by. Servers call an account that has no
    /// name of its own "default", or by its address.
    var name: String? {
        [alias, accountName, accountID].lazy
            .compactMap { $0?.trimmed.nilIfEmpty }
            .first { $0 != "default" && !$0.hasPrefix("http") }
    }

    /// The account's address, where its name is something else.
    var detail: String? {
        [accountID, accountName].lazy
            .compactMap { $0?.trimmed.nilIfEmpty }
            .first { $0 != name && !$0.hasPrefix("http") }
    }
}

/// A titled group of the marketplace.
struct PluginSection: Identifiable {
    var title: String
    var plugins: [Plugin]

    var id: String { title }

    /// What is connected first, then the rest as desktop groups it.
    static func sections(of catalog: [Plugin], matching query: String) -> [PluginSection] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let found = catalog.filter { $0.matches(terms) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let groups = Dictionary(grouping: found) { plugin in
            if plugin.isConnected { return "Connected" }
            return plugin.origin == "builtin" ? "Popular" : plugin.categoryTitle
        }
        let leading = ["Connected", "Popular", "Meetings", "Productivity"]
        let titles = leading + groups.keys.filter { !leading.contains($0) }.sorted()
        return titles.compactMap { title in
            groups[title].map { PluginSection(title: title, plugins: $0) }
        }
    }
}
