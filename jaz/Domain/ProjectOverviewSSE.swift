import Foundation

/// Project Overview deliverable models (artifacts, files, counts), top-level
/// `ProjectOverview` snapshot, and named SSE diff reducer.

nonisolated struct ProjectOverviewArtifact: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var kind: String
    var title: String
    var description: String?
    var threadID: String?
    var appID: String?
    var artifactType: String?
    var path: String?
    var previewURL: String?
    var sizeBytes: Int64?
    var version: Int?
    var createdBy: String?
    var createdAt: String?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case title
        case description
        case threadID = "thread_id"
        case appID = "app_id"
        case artifactType = "artifact_type"
        case path
        case previewURL = "preview_url"
        case sizeBytes = "size_bytes"
        case version
        case createdBy = "created_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        kind: String,
        title: String,
        description: String? = nil,
        threadID: String? = nil,
        appID: String? = nil,
        artifactType: String? = nil,
        path: String? = nil,
        previewURL: String? = nil,
        sizeBytes: Int64? = nil,
        version: Int? = nil,
        createdBy: String? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.description = description
        self.threadID = threadID
        self.appID = appID
        self.artifactType = artifactType
        self.path = path
        self.previewURL = previewURL
        self.sizeBytes = sizeBytes
        self.version = version
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "inline_artifact"
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Artifact"
        description = try container.decodeIfPresent(String.self, forKey: .description)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID)
        appID = try container.decodeIfPresent(String.self, forKey: .appID)
        artifactType = try container.decodeIfPresent(String.self, forKey: .artifactType)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        previewURL = try container.decodeIfPresent(String.self, forKey: .previewURL)
        sizeBytes = try container.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        version = try container.decodeIfPresent(Int.self, forKey: .version)
        createdBy = try container.decodeIfPresent(String.self, forKey: .createdBy)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    var kindLabel: String {
        switch kind {
        case "app":
            "App"
        case "run_file":
            "File"
        default:
            "Artifact"
        }
    }

    var systemImage: String {
        switch kind {
        case "app":
            "square.grid.2x2"
        case "run_file":
            "doc.text"
        default:
            "sparkles.rectangle.stack"
        }
    }
}

nonisolated struct ProjectOverviewFile: Codable, Identifiable, Equatable, Hashable, Sendable {
    var path: String
    var name: String
    var kind: String
    var sizeBytes: Int64
    var contentType: String?
    var revision: Int64
    var updatedBy: String?
    var updatedAt: String?

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case path
        case name
        case kind
        case sizeBytes = "size_bytes"
        case contentType = "content_type"
        case revision
        case updatedBy = "updated_by"
        case updatedAt = "updated_at"
    }

    init(
        path: String,
        name: String,
        kind: String = "file",
        sizeBytes: Int64 = 0,
        contentType: String? = nil,
        revision: Int64 = 0,
        updatedBy: String? = nil,
        updatedAt: String? = nil
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.contentType = contentType
        self.revision = revision
        self.updatedBy = updatedBy
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        let decodedName = try container.decodeIfPresent(String.self, forKey: .name)
        name = decodedName?.isEmpty == false ? decodedName! : (path.split(separator: "/").last.map(String.init) ?? path)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "file"
        sizeBytes = try container.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        contentType = try container.decodeIfPresent(String.self, forKey: .contentType)
        revision = try container.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        updatedBy = try container.decodeIfPresent(String.self, forKey: .updatedBy)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

nonisolated struct ProjectOverviewCounts: Codable, Equatable, Hashable, Sendable {
    var totalThreads: Int
    var workingThreads: Int
    var readyForReview: Int
    var needsAttention: Int
    var idleThreads: Int
    var resolved: Int
    var routines: Int
    var activeRoutines: Int
    var files: Int
    var artifacts: Int

    static let empty = ProjectOverviewCounts()

    enum CodingKeys: String, CodingKey {
        case totalThreads = "total_threads"
        case workingThreads = "working_threads"
        case readyForReview = "ready_for_review"
        case needsAttention = "needs_attention"
        case idleThreads = "idle_threads"
        case resolved
        case routines
        case activeRoutines = "active_routines"
        case files
        case artifacts
    }

    init(
        totalThreads: Int = 0,
        workingThreads: Int = 0,
        readyForReview: Int = 0,
        needsAttention: Int = 0,
        idleThreads: Int = 0,
        resolved: Int = 0,
        routines: Int = 0,
        activeRoutines: Int = 0,
        files: Int = 0,
        artifacts: Int = 0
    ) {
        self.totalThreads = totalThreads
        self.workingThreads = workingThreads
        self.readyForReview = readyForReview
        self.needsAttention = needsAttention
        self.idleThreads = idleThreads
        self.resolved = resolved
        self.routines = routines
        self.activeRoutines = activeRoutines
        self.files = files
        self.artifacts = artifacts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalThreads = try container.decodeIfPresent(Int.self, forKey: .totalThreads) ?? 0
        workingThreads = try container.decodeIfPresent(Int.self, forKey: .workingThreads) ?? 0
        readyForReview = try container.decodeIfPresent(Int.self, forKey: .readyForReview) ?? 0
        needsAttention = try container.decodeIfPresent(Int.self, forKey: .needsAttention) ?? 0
        idleThreads = try container.decodeIfPresent(Int.self, forKey: .idleThreads) ?? 0
        resolved = try container.decodeIfPresent(Int.self, forKey: .resolved) ?? 0
        routines = try container.decodeIfPresent(Int.self, forKey: .routines) ?? 0
        activeRoutines = try container.decodeIfPresent(Int.self, forKey: .activeRoutines) ?? 0
        files = try container.decodeIfPresent(Int.self, forKey: .files) ?? 0
        artifacts = try container.decodeIfPresent(Int.self, forKey: .artifacts) ?? 0
    }
}

nonisolated struct ProjectOverview: Codable, Equatable, Hashable, Sendable {
    var project: JazProject
    var statusCanvas: ProjectStatusCanvas?
    var coordinator: ProjectCoordinatorOverview?
    var threads: [ProjectOverviewThread]
    var routines: [ProjectOverviewRoutine]
    var artifacts: [ProjectOverviewArtifact]
    var files: [ProjectOverviewFile]
    var counts: ProjectOverviewCounts

    enum CodingKeys: String, CodingKey {
        case project
        case statusCanvas = "status_canvas"
        case coordinator
        case threads
        case routines
        case artifacts
        case files
        case counts
    }

    init(
        project: JazProject,
        statusCanvas: ProjectStatusCanvas? = nil,
        coordinator: ProjectCoordinatorOverview? = nil,
        threads: [ProjectOverviewThread] = [],
        routines: [ProjectOverviewRoutine] = [],
        artifacts: [ProjectOverviewArtifact] = [],
        files: [ProjectOverviewFile] = [],
        counts: ProjectOverviewCounts = .empty
    ) {
        self.project = project
        self.statusCanvas = statusCanvas
        self.coordinator = coordinator
        self.threads = threads
        self.routines = routines
        self.artifacts = artifacts
        self.files = files
        self.counts = counts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        project = try container.decode(JazProject.self, forKey: .project)
        statusCanvas = try container.decodeIfPresent(ProjectStatusCanvas.self, forKey: .statusCanvas)
        coordinator = try container.decodeIfPresent(ProjectCoordinatorOverview.self, forKey: .coordinator)
        threads = try container.decodeIfPresent([ProjectOverviewThread].self, forKey: .threads) ?? []
        routines = try container.decodeIfPresent([ProjectOverviewRoutine].self, forKey: .routines) ?? []
        artifacts = try container.decodeIfPresent([ProjectOverviewArtifact].self, forKey: .artifacts) ?? []
        files = try container.decodeIfPresent([ProjectOverviewFile].self, forKey: .files) ?? []
        counts = try container.decodeIfPresent(ProjectOverviewCounts.self, forKey: .counts) ?? .empty
    }
}

/// Named SSE frames emitted by `GET /v1/spaces/{id}/overview/events`.
nonisolated enum ProjectOverviewSSEEvent: Equatable, Sendable {
    case snapshot(ProjectOverview)
    case project(JazProject)
    case statusCanvas(ProjectStatusCanvas?)
    case coordinator(ProjectCoordinatorOverview?)
    case threadUpdated(ProjectOverviewThread)
    case threadRemoved(String)
    case routines([ProjectOverviewRoutine])
    case artifacts([ProjectOverviewArtifact])
    case files([ProjectOverviewFile], total: Int?)
    case counts(ProjectOverviewCounts)
    case closed(reason: String)

    static func decode(eventName: String, data: Data, using decoder: JSONDecoder = JSONDecoder()) -> ProjectOverviewSSEEvent? {
        switch eventName.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "snapshot":
            guard let overview = try? decoder.decode(ProjectOverview.self, from: data) else { return nil }
            return .snapshot(overview)
        case "project":
            struct Envelope: Decodable { var project: JazProject }
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
            return .project(envelope.project)
        case "status_canvas":
            struct Envelope: Decodable {
                var statusCanvas: ProjectStatusCanvas?
                enum CodingKeys: String, CodingKey { case statusCanvas = "status_canvas" }
            }
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
            return .statusCanvas(envelope.statusCanvas)
        case "coordinator":
            struct Envelope: Decodable { var coordinator: ProjectCoordinatorOverview? }
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
            return .coordinator(envelope.coordinator)
        case "thread_updated":
            guard let thread = try? decoder.decode(ProjectOverviewThread.self, from: data) else { return nil }
            return .threadUpdated(thread)
        case "thread_removed":
            struct Envelope: Decodable {
                var threadID: String
                enum CodingKeys: String, CodingKey { case threadID = "thread_id" }
            }
            guard let envelope = try? decoder.decode(Envelope.self, from: data), !envelope.threadID.isEmpty else { return nil }
            return .threadRemoved(envelope.threadID)
        case "routines":
            struct Envelope: Decodable { var routines: [ProjectOverviewRoutine]? }
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
            return .routines(envelope.routines ?? [])
        case "artifacts":
            struct Envelope: Decodable { var artifacts: [ProjectOverviewArtifact]? }
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
            return .artifacts(envelope.artifacts ?? [])
        case "files":
            struct Envelope: Decodable {
                var files: [ProjectOverviewFile]?
                var total: Int?
            }
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
            return .files(envelope.files ?? [], total: envelope.total)
        case "counts":
            guard let counts = try? decoder.decode(ProjectOverviewCounts.self, from: data) else { return nil }
            return .counts(counts)
        case "closed":
            struct Envelope: Decodable { var reason: String? }
            let envelope = try? decoder.decode(Envelope.self, from: data)
            return .closed(reason: envelope?.reason ?? "closed")
        default:
            return nil
        }
    }
}

extension ProjectOverview {
    /// Applies an incremental SSE diff event cleanly while preserving nested `parent -> child`
    /// thread structure (since server `thread_updated` frames flatten `children`).
    func applying(_ event: ProjectOverviewSSEEvent) -> ProjectOverview {
        var next = self
        switch event {
        case let .snapshot(snapshot):
            return snapshot
        case let .project(updatedProject):
            next.project = updatedProject
        case let .statusCanvas(canvas):
            next.statusCanvas = canvas
        case let .coordinator(coordinator):
            next.coordinator = coordinator
        case let .threadUpdated(updatedThread):
            next.threads = Self.upsertThread(updatedThread, in: next.threads)
        case let .threadRemoved(threadID):
            next.threads = Self.removeThread(id: threadID, from: next.threads)
        case let .routines(routines):
            next.routines = routines
        case let .artifacts(artifacts):
            next.artifacts = artifacts
        case let .files(files, total):
            next.files = files
            if let total {
                next.counts.files = total
            }
        case let .counts(counts):
            next.counts = counts
        case .closed:
            break
        }
        return next
    }

    private static func upsertThread(
        _ incoming: ProjectOverviewThread,
        in roots: [ProjectOverviewThread]
    ) -> [ProjectOverviewThread] {
        var tree = roots
        if updateInPlace(incoming, in: &tree) {
            return tree
        }
        let existing = extractThread(id: incoming.id, from: &tree)
        var node = incoming
        if node.children.isEmpty, let existing {
            node.children = existing.children
        }
        if let parentID = node.parentThreadID, !parentID.isEmpty, parentID != node.id {
            if insertChild(node, underParentID: parentID, in: &tree) {
                return tree
            }
        }
        tree.append(node)
        return tree
    }

    private static func updateInPlace(
        _ incoming: ProjectOverviewThread,
        in nodes: inout [ProjectOverviewThread]
    ) -> Bool {
        for index in nodes.indices {
            if nodes[index].id == incoming.id {
                guard nodes[index].parentThreadID == incoming.parentThreadID else {
                    return false
                }
                var updated = incoming
                if updated.children.isEmpty {
                    updated.children = nodes[index].children
                }
                nodes[index] = updated
                return true
            }
            if updateInPlace(incoming, in: &nodes[index].children) {
                return true
            }
        }
        return false
    }

    private static func extractThread(
        id: String,
        from nodes: inout [ProjectOverviewThread]
    ) -> ProjectOverviewThread? {
        for index in nodes.indices {
            if nodes[index].id == id {
                return nodes.remove(at: index)
            }
            if let found = extractThread(id: id, from: &nodes[index].children) {
                return found
            }
        }
        return nil
    }

    private static func insertChild(
        _ child: ProjectOverviewThread,
        underParentID parentID: String,
        in nodes: inout [ProjectOverviewThread]
    ) -> Bool {
        for index in nodes.indices {
            if nodes[index].id == parentID {
                nodes[index].children.append(child)
                return true
            }
            if insertChild(child, underParentID: parentID, in: &nodes[index].children) {
                return true
            }
        }
        return false
    }

    private static func removeThread(
        id: String,
        from nodes: [ProjectOverviewThread]
    ) -> [ProjectOverviewThread] {
        nodes.compactMap { node in
            if node.id == id {
                return nil
            }
            var copy = node
            copy.children = removeThread(id: id, from: copy.children)
            return copy
        }
    }
}
