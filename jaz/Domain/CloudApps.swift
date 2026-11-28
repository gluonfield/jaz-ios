import Foundation

nonisolated struct CloudApp: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var kind: String?
    var loopID: String?
    var currentVersion: Int?
    var visibility: String?
    var ownerDisplayName: String?
    var isOwner: Bool?
    var canEdit: Bool?
    var updatedAt: String?

    var isBoard: Bool { kind == "board" }
    var isRoutineOwned: Bool { loopID?.isEmpty == false }
    var isPersonal: Bool { (visibility ?? "private") == "private" }
    var canEditBoard: Bool { canEdit ?? isOwner ?? false }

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
        case kind
        case loopID = "loop_id"
        case currentVersion = "current_version"
        case visibility
        case ownerDisplayName = "owner_display_name"
        case isOwner = "is_owner"
        case canEdit = "can_edit"
        case updatedAt = "updated_at"
    }
}

nonisolated struct CloudAppList: Decodable, Sendable {
    private var apps: [CloudApp]?

    var boards: [CloudApp] { (apps ?? []).filter(\.isBoard) }
    var standaloneApps: [CloudApp] { (apps ?? []).filter { !$0.isBoard && !$0.isRoutineOwned } }
    var routineApps: [CloudApp] { (apps ?? []).filter { !$0.isBoard && $0.isRoutineOwned } }
}

nonisolated struct CloudAppResponse: Decodable, Sendable {
    var app: CloudApp
}

nonisolated struct CloudAppContentTicket: Decodable, Sendable {
    var ticket: String
    var entryPath: String

    enum CodingKeys: String, CodingKey {
        case ticket
        case entryPath = "entry_path"
    }
}

nonisolated struct CloudBoardView: Sendable {
    var app: CloudApp
    var layout: CloudBoardLayout
}

nonisolated struct CloudBoardLayout: Decodable, Sendable {
    var fontScale: Double?
    var gridCols: Int?
    var rowHeight: Int?
    var tiles: [CloudBoardTile]

    enum CodingKeys: String, CodingKey {
        case fontScale = "font_scale"
        case gridCols = "grid_cols"
        case rowHeight = "row_height"
        case tiles
    }

    init(fontScale: Double?, gridCols: Int?, rowHeight: Int?, tiles: [CloudBoardTile]) {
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
        tiles = try container.decode([CloudBoardTile]?.self, forKey: .tiles) ?? []
    }
}

nonisolated struct CloudBoardTile: Decodable, Identifiable, Sendable {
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

    enum ContentSource: Hashable, Sendable {
        case app(id: String, version: Int)
        case legacyWidget(id: String, version: Int)
    }

    var app: CloudApp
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

    var contentSource: ContentSource? {
        guard currentVersion > 0 else { return nil }
        if let legacyWidgetID {
            return .legacyWidget(id: legacyWidgetID, version: currentVersion)
        }
        return .app(id: app.id, version: currentVersion)
    }
}

nonisolated enum CloudBoardTileContent: Sendable, Equatable {
    case html(String)
    case markdown(String)
}
