import Foundation

/// A plugin installed on the Jaz server: skills and the views they show.
/// Mirrors the desktop's `Plugin`.
struct Plugin: Decodable, Hashable, Identifiable, Sendable {
    var name: String
    var displayName: String
    var iconDataURL: String?
    /// The view a plugin shows as its own page, when it has one.
    var page: Page?
    /// Cloud plugin catalog entries include `installed` and `enabled` flags;
    /// Local `/v1/plugins` returns installed plugins only (leaving both `nil`).
    var installed: Bool? = nil
    var enabled: Bool? = nil

    struct Page: Decodable, Hashable, Sendable {
        var view: String
    }

    var id: String { name }

    var isActivePage: Bool {
        page != nil && installed != false && enabled != false
    }

    enum CodingKeys: String, CodingKey {
        case name
        case displayName = "display_name"
        case iconDataURL = "icon_data_url"
        case page
        case installed
        case enabled
    }
}

struct InstalledPlugins: Decodable, Sendable {
    var plugins: [Plugin] = []

    enum CodingKeys: String, CodingKey {
        case plugins
    }
}

extension InstalledPlugins {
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
    /// Query items shared by Local `/v1/sessions/{id}/plugin-views/state` and
    /// Cloud `/v1/threads/{id}/plugin-views/state`.
    nonisolated var stateQueryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "reference", value: reference ?? ""),
            URLQueryItem(name: "file", value: file),
        ]
    }
}
