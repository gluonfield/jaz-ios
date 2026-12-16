import Foundation
import WidgetKit

struct PushRegistrationAPI {
    let client: APIClient
    let mode: ServerMode
    let installationID: String
    var selectedWidgets: () async throws -> Set<String> = {
        let widgets = try await WidgetCenter.shared.currentConfigurations()
        return Set(widgets.compactMap { $0.widgetConfigurationIntent(of: ChooseArtifact.self)?.artifact?.id })
    }

    private var path: String {
        mode == .cloud ? "/v1/devices/push" : "/v1/mobile/push"
    }

    func configured() async throws -> Bool {
        struct Status: Decodable {
            var configured: Bool
        }
        let status: Status = try await client.get(path)
        return status.configured
    }

    func register(token: String, environment: String) async throws {
        struct Registration: Encodable {
            var token: String
            var environment: String
            var installationID: String
            var widgetToken: String?
            var widgetApps: [String]?

            enum CodingKeys: String, CodingKey {
                case token, environment
                case installationID = "installation_id"
                case widgetToken = "widget_token"
                case widgetApps = "widget_apps"
            }
        }
        var body = Registration(token: token, environment: environment, installationID: installationID)
        if let data = UserDefaults(suiteName: SystemActionStore.suite)?.data(forKey: ArtifactCatalog.kind),
           let selected = try? await selectedWidgets() {
            let ids = ArtifactCatalog.sources.filter { $0.installation == installationID && selected.contains($0.id) }
            if !ids.isEmpty {
                body.widgetToken = data.map { String(format: "%02x", $0) }.joined()
                body.widgetApps = ids.prefix(64).map { $0.snapshot.id }
            }
        }
        try await client.send(path, method: mode == .cloud ? "POST" : "PUT", body: body)
    }

    func unregister() async throws {
        let target = RemoteSessionRepository.queryPath(path, queryItems: [URLQueryItem(name: "installation_id", value: installationID)])
        try await client.send(target, method: "DELETE", body: Optional<String>.none)
    }
}
