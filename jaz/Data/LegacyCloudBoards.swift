import Foundation

nonisolated struct LegacyCloudBoard: Decodable, Sendable {
    var id: String
    var name: String?
    var visibility: String?
    var ownerDisplayName: String?
    var isOwner: Bool?
    var canEdit: Bool?
    var updatedAt: String?
    var fontScale: Double?
    var gridCols: Int?
    var rowHeight: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, visibility
        case ownerDisplayName = "owner_display_name"
        case isOwner = "is_owner"
        case canEdit = "can_edit"
        case updatedAt = "updated_at"
        case fontScale = "font_scale"
        case gridCols = "grid_cols"
        case rowHeight = "row_height"
    }

    var app: PublishedApp {
        PublishedApp(
            id: id,
            title: name ?? "Board",
            kind: "board",
            visibility: visibility,
            ownerDisplayName: ownerDisplayName,
            isOwner: isOwner,
            canEdit: canEdit,
            updatedAt: updatedAt
        )
    }
}

nonisolated struct LegacyCloudBoardsResponse: Decodable, Sendable {
    var boards: [LegacyCloudBoard]?
}

nonisolated struct LegacyCloudBoardDetail: Decodable, Sendable {
    var board: LegacyCloudBoard
    private var items: [Tile]?
    private var widgets: [Tile]?

    var view: BoardView {
        BoardView(
            app: board.app,
            layout: BoardLayout(
                fontScale: board.fontScale,
                gridCols: board.gridCols,
                rowHeight: board.rowHeight,
                tiles: (items ?? widgets ?? []).map(\.tile)
            )
        )
    }

    private struct Tile: Decodable, Sendable {
        var widgetID: String
        var appID: String?
        var appKind: String?
        var title: String?
        var currentVersion: Int?
        var updatedAt: String?
        var widgetUpdatedAt: String?
        var loopID: String?
        var loopName: String?
        var loopStatus: String?
        var loopLastRunStatus: String?
        var loopLastRunAt: String?
        var lastError: String?
        var x: Int?
        var y: Int?
        var w: Int?
        var h: Int?

        enum CodingKeys: String, CodingKey {
            case title, x, y, w, h
            case widgetID = "widget_id"
            case appID = "app_id"
            case appKind = "app_kind"
            case currentVersion = "current_version"
            case updatedAt = "updated_at"
            case widgetUpdatedAt = "widget_updated_at"
            case loopID = "loop_id"
            case loopName = "loop_name"
            case loopStatus = "loop_status"
            case loopLastRunStatus = "loop_last_run_status"
            case loopLastRunAt = "loop_last_run_at"
            case lastError = "last_error"
        }

        var tile: BoardTile {
            let publishedAppID = appID?.nilIfEmpty
            let app = PublishedApp(
                id: publishedAppID ?? widgetID,
                title: title ?? loopName?.nilIfEmpty ?? "Widget",
                kind: appKind,
                loopID: loopID,
                contentKey: publishedAppID == nil ? nil : currentVersion.flatMap { $0 > 0 ? .legacyRevision($0) : nil },
                updatedAt: widgetUpdatedAt ?? updatedAt
            )
            let loop = loopID?.nilIfEmpty.map {
                BoardTile.Loop(
                    id: $0,
                    name: loopName,
                    status: loopStatus,
                    lastRunStatus: loopLastRunStatus,
                    lastRunAt: loopLastRunAt
                )
            }
            return BoardTile(
                app: app, x: x, y: y, w: w, h: h, loop: loop, lastError: lastError,
                legacyWidgetVersion: publishedAppID == nil ? currentVersion : nil
            )
        }
    }
}
