import AppIntents
import Foundation
import WidgetKit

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
    var link: URL? {
        guard snapshot.id.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil else { return nil }
        var parts = URLComponents()
        parts.scheme = "jaz"
        parts.host = "apps"
        parts.path = "/\(snapshot.id)"
        parts.queryItems = [URLQueryItem(name: "installation", value: installation)]
        return parts.url
    }

    var reviewLink: URL? { snapshot.reviewLink(from: link) }
    var expires: Date { Date(timeIntervalSince1970: grant.expires) }

    struct Mutation {
        let field: String
        let action: ArtifactAction
        let revision: Int
    }

    func fetch(_ mutation: Mutation? = nil, session: URLSession = Self.session) async throws -> ArtifactSnapshot {
        guard expires > Date() else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: server.appending(path: "app-widget"), timeoutInterval: 8)
        request.setValue(grant.ticket, forHTTPHeaderField: "X-Jaz-Widget-Ticket")
        if let mutation {
            guard mutation.revision >= 0, snapshot.permits(mutation.action, field: mutation.field) else { throw URLError(.userAuthenticationRequired) }
            request.httpMethod = "POST"
            request.setValue("\"rev-\(mutation.revision)\"", forHTTPHeaderField: "If-Match")
            request.setValue(mutation.action.rawValue, forHTTPHeaderField: "X-Jaz-Widget-Action")
            request.setValue(mutation.field, forHTTPHeaderField: "X-Jaz-Widget-Field")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200: break
        case 412: throw URLError(.resourceUnavailable)
        case 500...599: throw URLError(.cannotConnectToHost)
        default: throw URLError(.userAuthenticationRequired)
        }
        var result = try JSONDecoder().decode(ArtifactSnapshot.self, from: data)
        guard result.id == snapshot.id, result.isSupported else { throw URLError(.cannotParseResponse) }
        if result.bundle != snapshot.bundle || snapshot.readOnly == true {
            result.readOnly = true
        }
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
        let saved = try? JSONDecoder().decode([ArtifactSource].self, from: data)
        return saved?.filter { $0.snapshot.isSupported } ?? []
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

struct UpdateArtifact: AppIntent {
    static let title: LocalizedStringResource = "Update widget"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Artifact") var sourceID: String
    @Parameter(title: "Bundle") var bundle: String
    @Parameter(title: "Field") var field: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Revision") var revision: Int

    init() {}

    init(sourceID: String, snapshot: ArtifactSnapshot, field: String, action: ArtifactAction) {
        self.field = field
        self.action = action.rawValue
        self.sourceID = sourceID
        bundle = snapshot.bundle
        revision = snapshot.revision
    }

    func perform() async throws -> some IntentResult {
        guard let source = ArtifactCatalog.sources.first(where: { $0.id == sourceID }),
              source.snapshot.bundle == bundle, let action = ArtifactAction(rawValue: action) else {
            throw URLError(.resourceUnavailable)
        }
        do {
            _ = try await source.fetch(.init(field: field, action: action, revision: revision))
        } catch URLError.resourceUnavailable {
            // A newer revision already won. WidgetKit reloads the timeline on return.
        }
        return .result()
    }
}
