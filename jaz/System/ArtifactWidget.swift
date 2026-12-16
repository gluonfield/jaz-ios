import AppIntents
import Foundation
import WidgetKit

nonisolated struct ArtifactSnapshot: Codable, Sendable {
    struct Metric: Codable {
        struct Row: Codable {
            let label: String
            let value: String
        }

        let format: String
        let unit: String
        let value: Int
        let goal: Int
        let step: Int?
        let history: [Int]?
        let rows: [Row]?
        let tool: String?
    }

    let id: String
    let title: String
    let bundle: String
    let revision: Int
    let widget: Metric

    var isSupported: Bool {
        widget.format == "jaz-widget/1" && widget.goal > 0 && widget.value >= 0
            && (widget.history?.count ?? 7) == 7 && (widget.rows?.count ?? 0) <= 3
    }
}

nonisolated struct ArtifactGrant: Codable, Sendable {
    let snapshot: ArtifactSnapshot
    let ticket: String
    let expires: TimeInterval
}

nonisolated struct ArtifactSource: Codable, Identifiable, Sendable {
    let installation: String
    let server: URL
    let grant: ArtifactGrant

    var snapshot: ArtifactSnapshot { grant.snapshot }

    var id: String { "\(installation):\(snapshot.id)" }
    var link: URL? { URL(string: "jaz://apps/\(snapshot.id)?installation=\(installation)") }
    var expires: Date { Date(timeIntervalSince1970: grant.expires) }

    func fetch(increment revision: Int? = nil, session: URLSession = Self.session) async throws -> ArtifactSnapshot {
        guard expires > Date() else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: server.appending(path: "app-widget"), timeoutInterval: 8)
        request.setValue(grant.ticket, forHTTPHeaderField: "X-Jaz-Widget-Ticket")
        if let revision {
            request.httpMethod = "POST"
            request.setValue("\"rev-\(revision)\"", forHTTPHeaderField: "If-Match")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200: break
        case 412: throw URLError(.resourceUnavailable)
        case 500...599: throw URLError(.cannotConnectToHost)
        default: throw URLError(.userAuthenticationRequired)
        }
        let result = try JSONDecoder().decode(ArtifactSnapshot.self, from: data)
        guard result.id == snapshot.id, result.isSupported else { throw URLError(.cannotParseResponse) }
        return result
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
}

nonisolated enum ArtifactCatalog {
    static let kind = "jaz.artifact"

    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SystemActionStore.suite)?
            .appending(path: "Library/Caches/artifact-widgets.json")
    }

    static var sources: [ArtifactSource] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([ArtifactSource].self, from: data)) ?? []
    }

    static func save(_ sources: [ArtifactSource]) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(sources).write(to: file, options: [.atomic, .completeFileProtection])
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    static func clear() {
        guard let file else { return }
        try? FileManager.default.removeItem(at: file)
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
}

nonisolated struct ArtifactEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Artifact")
    static let defaultQuery = ArtifactQuery()
    let id: String
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

nonisolated struct ArtifactQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ArtifactEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ArtifactEntity] {
        ArtifactCatalog.sources.map { ArtifactEntity(id: $0.id, title: $0.snapshot.title) }
    }
}

struct ChooseArtifact: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose artifact"
    @Parameter(title: "Artifact") var artifact: ArtifactEntity?
}

struct IncrementArtifact: AppIntent {
    static let title: LocalizedStringResource = "Add to progress"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Artifact") var sourceID: String
    @Parameter(title: "Bundle") var bundle: String
    @Parameter(title: "Revision") var revision: Int

    init() {}

    init(sourceID: String, snapshot: ArtifactSnapshot) {
        self.sourceID = sourceID
        bundle = snapshot.bundle
        revision = snapshot.revision
    }

    func perform() async throws -> some IntentResult {
        guard let source = ArtifactCatalog.sources.first(where: { $0.id == sourceID }),
              source.snapshot.bundle == bundle, source.snapshot.widget.step != nil else {
            throw URLError(.resourceUnavailable)
        }
        do {
            _ = try await source.fetch(increment: revision)
        } catch URLError.resourceUnavailable {
            // A newer revision already won. WidgetKit reloads the timeline on return.
        }
        return .result()
    }
}
