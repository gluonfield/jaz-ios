import Foundation

/// What a published app is: a page that runs, a document that reads, or a
/// board that holds other apps as tiles.
nonisolated enum AppKind: String, CaseIterable, Encodable, Sendable {
    case artifact
    case document
    case board

    var label: String {
        switch self {
        case .artifact: "Interactive"
        case .document: "Document"
        case .board: "Board"
        }
    }

    /// The mark an app of this kind wears on its card.
    var symbol: String {
        switch self {
        case .artifact: "macwindow"
        case .document: "doc.text"
        case .board: "square.grid.2x2"
        }
    }
}

/// An app in the library of a local Jaz server or a Jaz Cloud workspace.
nonisolated struct PublishedApp: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var description: String?
    var kind: String?
    var loopID: String?
    var currentVersion: Int?
    var visibility: String?
    var ownerDisplayName: String?
    var isOwner: Bool?
    var canEdit: Bool?
    var capabilities: [String]?
    var allowedTools: [String]?
    /// The thread the app was saved from.
    var sourceThreadID: String?
    var status: String?
    var createdAt: String?
    var updatedAt: String?

    /// An app saved before kinds existed is one that runs.
    var appKind: AppKind { kind.flatMap(AppKind.init) ?? .artifact }
    var isBoard: Bool { appKind == .board }
    var isPersonal: Bool { (visibility ?? "private") == "private" }
    /// A private app can only be the person's own; the server marks the rest.
    var isOwn: Bool { isOwner == true || isPersonal }
    var canEditBoard: Bool { canEdit ?? isOwner ?? false }

    /// What the app shows, once it has a published version. A board shows
    /// its tiles instead.
    var contentSource: AppContentSource? {
        guard !isBoard, let version = currentVersion, version > 0 else { return nil }
        return .app(id: id, version: version)
    }

    var visibilityLabel: String {
        switch visibility {
        case "team": "Team"
        case "selected", "space": "Shared"
        default: "Personal"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case kind
        case loopID = "loop_id"
        case currentVersion = "current_version"
        case visibility
        case ownerDisplayName = "owner_display_name"
        case isOwner = "is_owner"
        case canEdit = "can_edit"
        case capabilities
        case allowedTools = "allowed_tools"
        case sourceThreadID = "source_thread_id"
        case status
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        title: String,
        description: String? = nil,
        kind: String? = nil,
        loopID: String? = nil,
        currentVersion: Int? = nil,
        visibility: String? = nil,
        ownerDisplayName: String? = nil,
        isOwner: Bool? = nil,
        canEdit: Bool? = nil,
        capabilities: [String]? = nil,
        allowedTools: [String]? = nil,
        sourceThreadID: String? = nil,
        status: String? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.kind = kind
        self.loopID = loopID
        self.currentVersion = currentVersion
        self.visibility = visibility
        self.ownerDisplayName = ownerDisplayName
        self.isOwner = isOwner
        self.canEdit = canEdit
        self.capabilities = capabilities
        self.allowedTools = allowedTools
        self.sourceThreadID = sourceThreadID
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        description = try container.decodeIfPresent(String.self, forKey: .description)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        loopID = try container.decodeIfPresent(String.self, forKey: .loopID)
        currentVersion = try container.decodeIfPresent(Int.self, forKey: .currentVersion)
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        ownerDisplayName = try container.decodeIfPresent(String.self, forKey: .ownerDisplayName)
        isOwner = try container.decodeIfPresent(Bool.self, forKey: .isOwner)
        canEdit = try container.decodeIfPresent(Bool.self, forKey: .canEdit)
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities)
        allowedTools = try container.decodeIfPresent([String].self, forKey: .allowedTools)
        sourceThreadID = try container.decodeIfPresent(String.self, forKey: .sourceThreadID)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

/// A tab of the Apps library: the apps that run or read, or the boards that
/// gather them.
nonisolated enum AppLibraryTab: CaseIterable, Sendable {
    case apps
    case boards

    var title: String {
        switch self {
        case .apps: "Apps"
        case .boards: "Boards"
        }
    }

    func holds(_ app: PublishedApp) -> Bool {
        app.isBoard == (self == .boards)
    }
}

/// A named run of apps in the library.
nonisolated struct AppShelf: Identifiable, Equatable, Sendable {
    var title: String?
    var apps: [PublishedApp]

    var id: String { title ?? "" }

    /// The apps of one kind that a search finds, the person's own before
    /// what others shared with them. The shelves are named only when both
    /// are there to tell apart; nothing found is no shelf at all.
    static func shelves(of apps: [PublishedApp], kind: AppKind?, query: String) -> [AppShelf] {
        let needle = query.trimmed
        let found = apps.filter { app in
            (kind == nil || app.appKind == kind)
                && (needle.isEmpty
                    || app.title.localizedCaseInsensitiveContains(needle)
                    || app.description?.localizedCaseInsensitiveContains(needle) == true)
        }
        let shared = found.filter { !$0.isOwn }
        guard !shared.isEmpty else {
            return found.isEmpty ? [] : [AppShelf(apps: found)]
        }
        return [AppShelf(title: "Yours", apps: found.filter(\.isOwn)), AppShelf(title: "Shared with you", apps: shared)]
            .filter { !$0.apps.isEmpty }
    }
}

nonisolated struct PublishedAppList: Decodable, Sendable {
    var apps: [PublishedApp]

    enum CodingKeys: String, CodingKey {
        case apps
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        apps = try container.decodeIfPresent([PublishedApp].self, forKey: .apps) ?? []
    }
}

nonisolated struct PublishedAppResponse: Decodable, Sendable {
    var app: PublishedApp
}

nonisolated struct AppContentTicket: Decodable, Sendable {
    var ticket: String
    var entryPath: String

    enum CodingKeys: String, CodingKey {
        case ticket
        case entryPath = "entry_path"
    }
}

/// Where an app's entry file is read from: a published version, or the
/// widget an older Cloud board still holds.
nonisolated enum AppContentSource: Hashable, Sendable {
    case app(id: String, version: Int)
    case legacyWidget(id: String, version: Int)
}

/// An app's entry file, as its viewer draws it.
nonisolated enum AppContent: Sendable, Equatable {
    case html(String)
    case markdown(String)
}

nonisolated struct BoardView: Sendable {
    var app: PublishedApp
    var layout: BoardLayout
}

nonisolated struct BoardLayout: Decodable, Sendable {
    var fontScale: Double?
    var gridCols: Int?
    var rowHeight: Int?
    var tiles: [BoardTile]

    enum CodingKeys: String, CodingKey {
        case fontScale = "font_scale"
        case gridCols = "grid_cols"
        case rowHeight = "row_height"
        case tiles
    }

    init(fontScale: Double?, gridCols: Int?, rowHeight: Int?, tiles: [BoardTile]) {
        self.fontScale = fontScale
        self.gridCols = gridCols
        self.rowHeight = rowHeight
        self.tiles = tiles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fontScale = try container.decodeIfPresent(Double.self, forKey: .fontScale)
        gridCols = try container.decodeIfPresent(Int.self, forKey: .gridCols)
        rowHeight = try container.decodeIfPresent(Int.self, forKey: .rowHeight)
        tiles = try container.decodeIfPresent([BoardTile].self, forKey: .tiles) ?? []
    }
}

nonisolated struct BoardTile: Decodable, Identifiable, Sendable {
    struct Loop: Decodable, Sendable {
        var id: String
        var name: String?
        var status: String?
        var lastRunStatus: String?
        var lastRunAt: String?

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case status
            case lastRunStatus = "last_run_status"
            case lastRunAt = "last_run_at"
        }
    }

    var app: PublishedApp
    var x: Int?
    var y: Int?
    var w: Int?
    var h: Int?
    var loop: Loop?
    var lastError: String?
    var legacyWidgetID: String? = nil

    enum CodingKeys: String, CodingKey {
        case app, x, y, w, h, loop
        case lastError = "last_error"
    }

    var id: String { legacyWidgetID ?? app.id }
    var loopID: String? { loop?.id.nilIfEmpty ?? app.loopID?.nilIfEmpty }
    var currentVersion: Int { app.currentVersion ?? 0 }
    var isRunning: Bool { loop?.lastRunStatus == "running" || loop?.lastRunStatus == "starting" }
    var hasFailed: Bool { loop?.lastRunStatus == "error" || loop?.lastRunStatus == "failed" || lastError?.isEmpty == false }

    var contentSource: AppContentSource? {
        guard currentVersion > 0 else { return nil }
        if let legacyWidgetID {
            return .legacyWidget(id: legacyWidgetID, version: currentVersion)
        }
        return .app(id: app.id, version: currentVersion)
    }
}
