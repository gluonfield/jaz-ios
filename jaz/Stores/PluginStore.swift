import Foundation
import Observation

@MainActor
@Observable
final class PluginStore {
    private let connection: ConnectionStore
    private(set) var catalog: [Plugin] = []
    private(set) var busy: String?
    private(set) var loadError: String?
    private(set) var loading = false
    private var revision = 0
    let icons = MenuIcons()

    var pages: [Plugin] { catalog.filter(\.isActivePage) }

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func refresh() async {
        guard let repository = connection.repository else { return }
        revision += 1
        let request = revision
        loading = true
        defer {
            if revision == request { loading = false }
        }
        do {
            let plugins = try await repository.plugins()
            guard revision == request, connection.repository === repository else { return }
            catalog = plugins
            loadError = nil
            icons.draw(pages.map { ($0.id, $0.iconDataURL) })
        } catch {
            if revision == request && connection.repository === repository && !Task.isCancelled {
                loadError = error.localizedDescription
            }
        }
    }

    func page(named name: String) -> Plugin? {
        pages.first { $0.name == name }
    }

    enum Action: String {
        case install = "Install"
        case connect = "Connect"
        case enable = "Enable"
    }

    func action(for plugin: Plugin) -> Action? {
        guard loadError == nil && connection.canWriteWorkspace else { return nil }
        if plugin.installed == false {
            guard plugin.origin == "marketplace", plugin.source != nil,
                  !connection.isCloud || connection.cloudRole == "admin" else { return nil }
            if plugin.auth == nil { return .install }
        } else if plugin.enabled == false {
            return .enable
        }
        if let auth = plugin.auth, !auth.connected, auth.status == "available",
           ["oauth", "session", "mcp_oauth", "mcp_connection"].contains(auth.kind) {
            return .connect
        }
        return nil
    }

    func perform(_ action: Action, on plugin: Plugin) async throws -> PluginSignIn? {
        guard let repository = connection.repository, busy == nil,
              catalog.contains(plugin), self.action(for: plugin) == action else { return nil }
        busy = plugin.id
        defer { busy = nil }
        switch action {
        case .install: try await repository.installPlugin(plugin)
        case .enable: try await repository.enablePlugin(plugin.id)
        case .connect:
            let signIn = try await repository.connectPlugin(plugin.id)
            guard connection.repository === repository else { return nil }
            return signIn
        }
        await refresh()
        return nil
    }

    func reset() {
        revision += 1
        catalog = []
        loading = false
        loadError = nil
        icons.reset()
    }
}
