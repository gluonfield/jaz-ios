import Foundation
import Observation

/// The installed plugins that show a page of their own, such as Tenders.
/// Desktop lists them in its navigation rail after the sidebar apps.
@MainActor
@Observable
final class PluginStore {
    private let connection: ConnectionStore

    private(set) var pages: [Plugin] = []
    private(set) var hasLoaded = false
    let icons = MenuIcons()

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func refresh() async {
        guard let repository = connection.repository else { return }
        // A failed refresh, or a server from before plugins, keeps the last list.
        if let plugins = try? await repository.plugins() {
            pages = plugins.filter { $0.page != nil }
        }
        hasLoaded = true
        icons.draw(Dictionary(pages.compactMap { plugin in plugin.iconDataURL.map { (plugin.id, $0) } }) { first, _ in first })
    }

    func page(named name: String) -> Plugin? {
        pages.first { $0.name == name }
    }

    func reset() {
        pages = []
        hasLoaded = false
        icons.reset()
    }
}
