import Foundation

struct Plugin: Decodable, Hashable, Identifiable, Sendable {
    var catalogID: String?
    var name: String
    var displayName: String
    var iconDataURL: String?
    var description: String?
    var author: String?
    var origin: String?
    var auth: Auth?
    var source: Source?
    var configVariables: [ConfigVariable]?
    var configSet: [String: Bool]?
    var page: Page?
    var installed: Bool?
    var enabled: Bool?

    struct Auth: Decodable, Hashable, Sendable {
        var kind: String
        var status: String
        var connected: Bool
        var reason: String?
    }

    struct Source: Decodable, Hashable, Sendable {
        var id: String?
        var repository: String
    }

    struct ConfigVariable: Decodable, Hashable, Sendable {
        var name: String
        var required: Bool?
    }

    var needsConfig: Bool {
        configVariables?.contains { $0.required == true && configSet?[$0.name] != true } == true
    }

    struct Page: Decodable, Hashable, Sendable {
        var view: String
    }

    var id: String { catalogID ?? name }

    var isActivePage: Bool {
        page != nil && installed != false && enabled != false
    }

    enum CodingKeys: String, CodingKey {
        case catalogID = "id"
        case configVariables = "config_variables"
        case configSet = "config_set"
        case name, description, author, origin, auth, source, page, installed, enabled
        case displayName = "display_name"
        case iconDataURL = "icon_data_url"
    }
}

struct PluginCatalog: Decodable, Sendable {
    let plugins: [Plugin]

    enum CodingKeys: String, CodingKey {
        case plugins
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plugins = try container.decodeIfPresent([Plugin].self, forKey: .plugins) ?? []
    }
}

/// A plugin's page: its view's HTML and what the view draws, one item for
/// each folder whose threads show the plugin's views.
struct PluginPage: Decodable, Equatable, Sendable {
    var view: String
    var items: JSONValue
}

/// The part of a thread's overview iOS reads: the views it has shown.
struct SessionPluginViews: Decodable, Sendable {
    var pluginViews: [PluginView]?

    enum CodingKeys: String, CodingKey {
        case pluginViews = "plugin_views"
    }
}

struct OpenPluginViewRequest: Encodable, Sendable {
    var reference: String
    var file: String
    var name: String
    var title: String
}

extension PluginView {
    nonisolated var stateQueryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "reference", value: reference ?? ""),
            URLQueryItem(name: "file", value: file),
        ]
    }
}
