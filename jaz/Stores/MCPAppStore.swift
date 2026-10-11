import Foundation
import Observation
import UIKit

/// The sidebar apps connected MCP servers declare, such as CRM and Tasks.
/// Each app's host stays alive once opened, as the desktop keeps every
/// sidebar app mounted, so returning to it finds the app as the user left it.
@MainActor
@Observable
final class MCPAppStore {
    private let connection: ConnectionStore

    private(set) var sidebarApps: [MCPEntrypoint] = []
    private(set) var icons: [String: UIImage] = [:]
    private(set) var hasLoaded = false
    @ObservationIgnored private var hosts: [String: MCPAppHost] = [:]
    @ObservationIgnored private var iconDrawing: Task<Void, Never>?

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func refresh() async {
        guard let repository = connection.repository else { return }
        do {
            let entrypoints = try await repository.mcpEntrypoints()
            sidebarApps = entrypoints.filter(\.isSidebarApp)
            let current = Set(sidebarApps.map(\.id))
            for (id, host) in hosts where !current.contains(id) {
                host.close()
                hosts[id] = nil
            }
        } catch {
            // Keep the last known apps through a failed refresh.
        }
        hasLoaded = true
        drawIcons()
    }

    // Menus can't draw an icon as it loads, so each is ready before it shows.
    private func drawIcons() {
        let renderer = MCPAppIconRenderer.shared
        var drawn: [String: UIImage] = [:]
        for entry in sidebarApps {
            if let icon = entry.icon, let image = renderer.storedImage(for: icon, side: 20) {
                drawn[entry.id] = image
            }
        }
        icons = drawn
        iconDrawing?.cancel()
        let missing = sidebarApps.filter { $0.icon != nil && drawn[$0.id] == nil }
        guard !missing.isEmpty else { return }
        iconDrawing = Task { [drawn] in
            // Drawing a new icon starts WebKit, whose processes hold the main
            // thread while they launch. The menu shows initials until the app
            // has finished opening.
            try? await Task.sleep(for: .seconds(3))
            var drawn = drawn
            for entry in missing {
                guard !Task.isCancelled else { return }
                if let icon = entry.icon, let image = await renderer.image(for: icon, side: 20) {
                    drawn[entry.id] = image
                }
            }
            guard !Task.isCancelled else { return }
            icons = drawn
        }
    }

    func app(serverID: String, tool: String) -> MCPEntrypoint? {
        sidebarApps.first { $0.serverID == serverID && $0.tool == tool }
    }

    func host(for entry: MCPEntrypoint) -> MCPAppHost {
        if let host = hosts[entry.id] {
            return host
        }
        let host = MCPAppHost(entry: entry, connection: connection)
        hosts[entry.id] = host
        return host
    }

    func reset() {
        iconDrawing?.cancel()
        iconDrawing = nil
        for host in hosts.values {
            host.close()
        }
        hosts = [:]
        sidebarApps = []
        icons = [:]
        hasLoaded = false
    }
}
