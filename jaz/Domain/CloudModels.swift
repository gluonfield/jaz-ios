import Foundation

nonisolated enum CloudSteerMode: String, Encodable, Sendable {
    case steer
    case queue
    case interrupt
}

nonisolated struct CloudThreadUserState: Codable, Equatable, Sendable {
    var threadID: String?
    var userID: String?
    var pinned: Bool?
    var archived: Bool?
    var lastReadSeq: Int?
    var personalSourcesEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case userID = "user_id"
        case pinned
        case archived
        case lastReadSeq = "last_read_seq"
        case personalSourcesEnabled = "personal_sources_enabled"
    }
}

nonisolated struct CloudThread: Decodable, Equatable, Sendable {
    var id: String
    var orgID: String?
    var ownerUserID: String?
    var spaceID: String?
    var runID: String?
    var visibility: String?
    var sourceType: String?
    var sourceID: String?
    var title: String
    var status: String
    var turnEpoch: Int?
    var lastSeq: Int?
    var modelProfileID: String?
    var model: String?
    var reasoningEffort: String?
    var pinned: Bool?
    var archived: Bool?
    var personalSourcesEnabled: Bool?
    var userState: CloudThreadUserState?
    var createdAt: String?
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case orgID = "org_id"
        case ownerUserID = "owner_user_id"
        case spaceID = "space_id"
        case runID = "run_id"
        case visibility
        case sourceType = "source_type"
        case sourceID = "source_id"
        case title
        case status
        case turnEpoch = "turn_epoch"
        case lastSeq = "last_seq"
        case modelProfileID = "model_profile_id"
        case model
        case reasoningEffort = "reasoning_effort"
        case pinned
        case archived
        case personalSourcesEnabled = "personal_sources_enabled"
        case userState = "user_state"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        orgID = try container.decodeIfPresent(String.self, forKey: .orgID)
        ownerUserID = try container.decodeIfPresent(String.self, forKey: .ownerUserID)
        let rawSpaceID = try container.decodeIfPresent(String.self, forKey: .spaceID)
        spaceID = rawSpaceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawSpaceID : nil
        runID = try container.decodeIfPresent(String.self, forKey: .runID)
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        sourceType = try container.decodeIfPresent(String.self, forKey: .sourceType)
        sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        turnEpoch = try container.decodeIfPresent(Int.self, forKey: .turnEpoch)
        lastSeq = try container.decodeIfPresent(Int.self, forKey: .lastSeq)
        modelProfileID = try container.decodeIfPresent(String.self, forKey: .modelProfileID)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned)
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived)
        personalSourcesEnabled = try container.decodeIfPresent(Bool.self, forKey: .personalSourcesEnabled)
        userState = try container.decodeIfPresent(CloudThreadUserState.self, forKey: .userState)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? createdAt ?? ""
    }

    var effectivePinned: Bool {
        userState?.pinned ?? pinned ?? false
    }

    var effectiveArchived: Bool {
        userState?.archived ?? archived ?? false
    }

    var effectiveUnread: Bool? {
        guard let lastSeq, let lastReadSeq = userState?.lastReadSeq else { return nil }
        return lastSeq > lastReadSeq
    }

    var isBotThread: Bool {
        sourceType == "bot"
    }
}

nonisolated struct CloudThreadsResponse: Decodable, Sendable {
    var threads: [CloudThread]?
}

nonisolated struct CloudThreadDetailResponse: Decodable, Sendable {
    var thread: CloudThread
    var events: [CloudSessionEvent]?

    enum CodingKeys: String, CodingKey {
        case thread
        case events
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let wrapped = try? container.decode(CloudThread.self, forKey: .thread) {
            thread = wrapped
            events = try container.decodeIfPresent([CloudSessionEvent].self, forKey: .events)
            return
        }
        thread = try CloudThread(from: decoder)
        events = nil
    }
}

nonisolated struct CloudCreateThreadRequest: Encodable, Sendable {
    var title: String?
    var spaceID: String?
    var modelProfileID: String?
    var model: String?
    var reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case title
        case spaceID = "space_id"
        case modelProfileID = "model_profile_id"
        case model
        case reasoningEffort = "reasoning_effort"
    }
}

nonisolated struct CloudTurn: Decodable, Equatable, Sendable {
    var id: String
    var threadID: String
    var orgID: String?
    var actorUserID: String?
    var clientRequestID: String?
    var turnEpoch: Int
    var workerRelease: String?
    var status: String
    var createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case threadID = "thread_id"
        case orgID = "org_id"
        case actorUserID = "actor_user_id"
        case clientRequestID = "client_request_id"
        case turnEpoch = "turn_epoch"
        case workerRelease = "worker_release"
        case status
        case createdAt = "created_at"
    }
}

nonisolated struct CloudCreateTurnRequest: Encodable, Sendable {
    var text: String
    var clientRequestID: String

    enum CodingKeys: String, CodingKey {
        case text
        case clientRequestID = "client_request_id"
    }
}

nonisolated struct CloudCreateTurnResponse: Decodable, Equatable, Sendable {
    var turn: CloudTurn
    var replayed: Bool?
}

nonisolated struct CloudSteerRequest: Encodable, Sendable {
    var text: String
    var mode: CloudSteerMode
    var clientRequestID: String

    enum CodingKeys: String, CodingKey {
        case text
        case mode
        case clientRequestID = "client_request_id"
    }
}

nonisolated struct CloudSteerResponse: Decodable, Equatable, Sendable {
    var mode: String?
    var action: String?
    var queued: Bool?
    var signaled: Bool?
    var turn: CloudTurn?
    var replayed: Bool?
}

nonisolated struct CloudCancelResponse: Decodable, Equatable, Sendable {
    var canceled: Bool
    var threadID: String?

    enum CodingKeys: String, CodingKey {
        case canceled
        case threadID = "thread_id"
    }
}

nonisolated struct CloudUserStateUpdateRequest: Encodable, Sendable {
    var pinned: Bool?
    var archived: Bool?
    var lastReadSeq: Int?
    var personalSourcesEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case pinned
        case archived
        case lastReadSeq = "last_read_seq"
        case personalSourcesEnabled = "personal_sources_enabled"
    }
}

nonisolated struct CloudSessionEvent: Decodable, Equatable, Sendable {
    var threadID: String
    var seq: Int
    var orgID: String?
    var turnEpoch: Int
    var actorUserID: String?
    var type: String
    var payload: JSONValue
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case seq
        case orgID = "org_id"
        case turnEpoch = "turn_epoch"
        case actorUserID = "actor_user_id"
        case type
        case payload
        case createdAt = "created_at"
    }

    init(
        threadID: String,
        seq: Int,
        orgID: String? = nil,
        turnEpoch: Int = 0,
        actorUserID: String? = nil,
        type: String,
        payload: JSONValue = .object([:]),
        createdAt: String = ""
    ) {
        self.threadID = threadID
        self.seq = seq
        self.orgID = orgID
        self.turnEpoch = turnEpoch
        self.actorUserID = actorUserID
        self.type = type
        self.payload = payload
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID) ?? ""
        seq = try container.decodeIfPresent(Int.self, forKey: .seq) ?? 0
        orgID = try container.decodeIfPresent(String.self, forKey: .orgID)
        turnEpoch = try container.decodeIfPresent(Int.self, forKey: .turnEpoch) ?? 0
        actorUserID = try container.decodeIfPresent(String.self, forKey: .actorUserID)
        type = try container.decode(String.self, forKey: .type)
        payload = (try? container.decodeIfPresent(JSONValue.self, forKey: .payload)) ?? .object([:])
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }
}

nonisolated struct CloudModelProfile: Decodable, Equatable, Sendable {
    var profileID: String
    var provider: String
    var displayName: String
    var agent: String?
    var baseURL: String?
    var defaultModel: String?
    var models: [String]?
    var defaultEffort: String?

    enum CodingKeys: String, CodingKey {
        case profileID = "profile_id"
        case provider
        case displayName = "display_name"
        case agent
        case baseURL = "base_url"
        case defaultModel = "default_model"
        case models
        case defaultEffort = "default_effort"
    }
}

nonisolated struct CloudModelsResponse: Decodable, Sendable {
    var models: [CloudModelProfile]?
}

nonisolated struct CloudSpace: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var orgID: String?
    var name: String
    var visibility: String
    var createdBy: String?
    var canEdit: Bool?
    var memberCount: Int?
    var createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case orgID = "org_id"
        case name
        case visibility
        case createdBy = "created_by"
        case canEdit = "can_edit"
        case memberCount = "member_count"
        case createdAt = "created_at"
    }

    init(
        id: String,
        orgID: String? = nil,
        name: String,
        visibility: String = "team",
        createdBy: String? = nil,
        canEdit: Bool? = nil,
        memberCount: Int? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.orgID = orgID
        self.name = name
        self.visibility = visibility
        self.createdBy = createdBy
        self.canEdit = canEdit
        self.memberCount = memberCount
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        orgID = try container.decodeIfPresent(String.self, forKey: .orgID)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Space"
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility) ?? "team"
        createdBy = try container.decodeIfPresent(String.self, forKey: .createdBy)
        canEdit = try container.decodeIfPresent(Bool.self, forKey: .canEdit)
        memberCount = try container.decodeIfPresent(Int.self, forKey: .memberCount)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

nonisolated struct CloudSpacesResponse: Decodable, Sendable {
    var spaces: [CloudSpace]?
}

nonisolated struct CloudCreateSpaceRequest: Encodable, Sendable {
    var name: String
    var visibility: String
}

nonisolated struct CloudBoard: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var orgID: String?
    var ownerUserID: String?
    var ownerDisplayName: String?
    var ownerEmail: String?
    var name: String
    var visibility: String
    var gridCols: Int?
    var rowHeight: Int?
    var fontScale: Double?
    var isDefault: Bool?
    var isOwner: Bool?
    var canEdit: Bool?
    var createdAt: String?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case orgID = "org_id"
        case ownerUserID = "owner_user_id"
        case ownerDisplayName = "owner_display_name"
        case ownerEmail = "owner_email"
        case name
        case visibility
        case gridCols = "grid_cols"
        case rowHeight = "row_height"
        case fontScale = "font_scale"
        case isDefault = "is_default"
        case isOwner = "is_owner"
        case canEdit = "can_edit"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        orgID: String? = nil,
        ownerUserID: String? = nil,
        ownerDisplayName: String? = nil,
        ownerEmail: String? = nil,
        name: String,
        visibility: String = "private",
        gridCols: Int? = nil,
        rowHeight: Int? = nil,
        fontScale: Double? = nil,
        isDefault: Bool? = nil,
        isOwner: Bool? = nil,
        canEdit: Bool? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.orgID = orgID
        self.ownerUserID = ownerUserID
        self.ownerDisplayName = ownerDisplayName
        self.ownerEmail = ownerEmail
        self.name = name
        self.visibility = visibility
        self.gridCols = gridCols
        self.rowHeight = rowHeight
        self.fontScale = fontScale
        self.isDefault = isDefault
        self.isOwner = isOwner
        self.canEdit = canEdit
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        orgID = try container.decodeIfPresent(String.self, forKey: .orgID)
        ownerUserID = try container.decodeIfPresent(String.self, forKey: .ownerUserID)
        ownerDisplayName = try container.decodeIfPresent(String.self, forKey: .ownerDisplayName)
        ownerEmail = try container.decodeIfPresent(String.self, forKey: .ownerEmail)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Board"
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility) ?? "private"
        gridCols = try container.decodeIfPresent(Int.self, forKey: .gridCols)
        rowHeight = try container.decodeIfPresent(Int.self, forKey: .rowHeight)
        fontScale = try container.decodeIfPresent(Double.self, forKey: .fontScale)
        isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault)
        isOwner = try container.decodeIfPresent(Bool.self, forKey: .isOwner)
        canEdit = try container.decodeIfPresent(Bool.self, forKey: .canEdit)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    var isPersonal: Bool {
        visibility == "private"
    }

    var visibilityLabel: String {
        switch visibility {
        case "team": "Team"
        case "selected": "Shared"
        default: "Personal"
        }
    }
}

nonisolated struct CloudBoardsResponse: Decodable, Sendable {
    var boards: [CloudBoard]?
}

nonisolated struct CloudCreateBoardRequest: Encodable, Sendable {
    var name: String
    var visibility: String
}

nonisolated struct CloudBoardItem: Codable, Identifiable, Hashable, Sendable {
    enum ContentSource: Hashable, Sendable {
        case app(id: String, version: Int)
        case legacyWidget(id: String, version: Int)
    }

    var boardID: String
    var widgetID: String
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var placedBy: String?
    var loopID: String
    var appID: String?
    var loopName: String
    var loopStatus: String
    var loopLastRunStatus: String?
    var loopLastRunAt: String?
    var title: String
    var currentVersion: Int
    var sizeHint: String?
    var lastError: String?
    var widgetUpdatedAt: String?

    var id: String { widgetID }
    var isRoutine: Bool { !loopID.isEmpty }

    var contentSource: ContentSource? {
        guard currentVersion > 0 else { return nil }
        if let appID, !appID.isEmpty {
            return .app(id: appID, version: currentVersion)
        }
        return .legacyWidget(id: widgetID, version: currentVersion)
    }

    enum CodingKeys: String, CodingKey {
        case boardID = "board_id"
        case widgetID = "widget_id"
        case x
        case y
        case w
        case h
        case placedBy = "placed_by"
        case loopID = "loop_id"
        case appID = "app_id"
        case loopName = "loop_name"
        case loopStatus = "loop_status"
        case loopLastRunStatus = "loop_last_run_status"
        case loopLastRunAt = "loop_last_run_at"
        case title
        case currentVersion = "current_version"
        case sizeHint = "size_hint"
        case lastError = "last_error"
        case widgetUpdatedAt = "widget_updated_at"
    }

    init(
        boardID: String = "",
        widgetID: String,
        x: Int = 0,
        y: Int = 0,
        w: Int = 6,
        h: Int = 4,
        placedBy: String? = nil,
        loopID: String = "",
        appID: String? = nil,
        loopName: String = "",
        loopStatus: String = "active",
        loopLastRunStatus: String? = nil,
        loopLastRunAt: String? = nil,
        title: String,
        currentVersion: Int = 0,
        sizeHint: String? = nil,
        lastError: String? = nil,
        widgetUpdatedAt: String? = nil
    ) {
        self.boardID = boardID
        self.widgetID = widgetID
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.placedBy = placedBy
        self.loopID = loopID
        self.appID = appID
        self.loopName = loopName
        self.loopStatus = loopStatus
        self.loopLastRunStatus = loopLastRunStatus
        self.loopLastRunAt = loopLastRunAt
        self.title = title
        self.currentVersion = currentVersion
        self.sizeHint = sizeHint
        self.lastError = lastError
        self.widgetUpdatedAt = widgetUpdatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        boardID = try container.decodeIfPresent(String.self, forKey: .boardID) ?? ""
        widgetID = try container.decode(String.self, forKey: .widgetID)
        x = try container.decodeIfPresent(Int.self, forKey: .x) ?? 0
        y = try container.decodeIfPresent(Int.self, forKey: .y) ?? 0
        w = try container.decodeIfPresent(Int.self, forKey: .w) ?? 6
        h = try container.decodeIfPresent(Int.self, forKey: .h) ?? 4
        placedBy = try container.decodeIfPresent(String.self, forKey: .placedBy)
        loopID = try container.decodeIfPresent(String.self, forKey: .loopID) ?? ""
        appID = try container.decodeIfPresent(String.self, forKey: .appID)
        loopName = try container.decodeIfPresent(String.self, forKey: .loopName) ?? ""
        loopStatus = try container.decodeIfPresent(String.self, forKey: .loopStatus) ?? "active"
        loopLastRunStatus = try container.decodeIfPresent(String.self, forKey: .loopLastRunStatus)
        loopLastRunAt = try container.decodeIfPresent(String.self, forKey: .loopLastRunAt)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? (loopName.isEmpty ? "Widget" : loopName)
        currentVersion = try container.decodeIfPresent(Int.self, forKey: .currentVersion) ?? 0
        sizeHint = try container.decodeIfPresent(String.self, forKey: .sizeHint)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        widgetUpdatedAt = try container.decodeIfPresent(String.self, forKey: .widgetUpdatedAt)
    }

    var isRunning: Bool {
        loopLastRunStatus == "running" || loopLastRunStatus == "starting"
    }

    var hasFailed: Bool {
        loopLastRunStatus == "error" || loopLastRunStatus == "failed" || !(lastError ?? "").isEmpty
    }
}

nonisolated struct CloudBoardDetail: Decodable, Hashable, Sendable {
    var board: CloudBoard
    var items: [CloudBoardItem]

    enum CodingKeys: String, CodingKey {
        case board
        case items
        case widgets
    }

    init(board: CloudBoard, items: [CloudBoardItem]) {
        self.board = board
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        board = try container.decode(CloudBoard.self, forKey: .board)
        if let decodedItems = try container.decodeIfPresent([CloudBoardItem].self, forKey: .items) {
            items = decodedItems
        } else if let decodedWidgets = try container.decodeIfPresent([CloudBoardItem].self, forKey: .widgets) {
            items = decodedWidgets
        } else {
            items = []
        }
    }
}

nonisolated enum CloudBoardTileContent: Sendable, Equatable {
    case html(String)
    case markdown(String)
}

nonisolated struct CloudApp: Decodable, Identifiable, Sendable {
    var id: String
    var title: String
    var loopID: String?

    var isRoutineOwned: Bool { loopID?.isEmpty == false }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case loopID = "loop_id"
    }
}

nonisolated struct CloudAppList: Decodable, Sendable {
    private var apps: [CloudApp]?

    var standaloneApps: [CloudApp] { (apps ?? []).filter { !$0.isRoutineOwned } }
    var routineApps: [CloudApp] { (apps ?? []).filter(\.isRoutineOwned) }
}

nonisolated struct CloudAppContentTicket: Decodable, Sendable {
    var ticket: String
    var entryPath: String

    enum CodingKeys: String, CodingKey {
        case ticket
        case entryPath = "entry_path"
    }
}

nonisolated struct CloudWidget: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var orgID: String?
    var ownerUserID: String?
    var loopID: String
    var title: String
    var currentVersion: Int
    var sizeHint: String?
    var lastError: String?
    var createdAt: String?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case orgID = "org_id"
        case ownerUserID = "owner_user_id"
        case loopID = "loop_id"
        case title
        case currentVersion = "current_version"
        case sizeHint = "size_hint"
        case lastError = "last_error"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

nonisolated struct CloudWidgetsResponse: Decodable, Sendable {
    var widgets: [CloudWidget]?
}

nonisolated struct CloudBotFile: Decodable, Sendable {
    var name: String
    var content: String
    var version: String
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case name
        case content
        case version
        case updatedAt = "updated_at"
    }
}

nonisolated struct CloudBotFilesResponse: Decodable, Sendable {
    var files: [CloudBotFile]?
}

nonisolated struct CloudPresignUploadRequest: Encodable, Sendable {
    var relpath: String
    var contentType: String
    var sha256: String
    var sizeBytes: Int

    enum CodingKeys: String, CodingKey {
        case relpath
        case contentType = "content_type"
        case sha256
        case sizeBytes = "size_bytes"
    }
}

nonisolated struct CloudPresignUploadResponse: Decodable, Equatable, Sendable {
    var inputID: String
    var relpath: String
    var objectKey: String
    var contentType: String?
    var putURL: String
    var headers: [String: String]?

    enum CodingKeys: String, CodingKey {
        case inputID = "input_id"
        case relpath
        case objectKey = "object_key"
        case contentType = "content_type"
        case putURL = "put_url"
        case headers
    }
}

nonisolated struct CloudCommitUploadRequest: Encodable, Sendable {
    var inputID: String
    var relpath: String
    var objectKey: String
    var sha256: String
    var sizeBytes: Int
    var contentType: String

    enum CodingKeys: String, CodingKey {
        case inputID = "input_id"
        case relpath
        case objectKey = "object_key"
        case sha256
        case sizeBytes = "size_bytes"
        case contentType = "content_type"
    }
}

nonisolated struct CloudCommitUploadResponse: Decodable, Equatable, Sendable {
    var runID: String?
    var uploadSeq: Int?
    var inputID: String?
    var relpath: String?
    var objectKey: String?
    var sha256: String?
    var sizeBytes: Int?
    var contentType: String?
    var createdAt: String?
    var attachment: Attachment?

    enum CodingKeys: String, CodingKey {
        case runID = "run_id"
        case uploadSeq = "upload_seq"
        case inputID = "input_id"
        case relpath
        case objectKey = "object_key"
        case sha256
        case sizeBytes = "size_bytes"
        case contentType = "content_type"
        case createdAt = "created_at"
        case attachment
    }
}

nonisolated struct CloudLoopWebhookSecret: Decodable, Equatable, Sendable {
    var secret: String
    var webhookURL: String

    enum CodingKeys: String, CodingKey {
        case secret
        case webhookURL = "webhook_url"
    }
}
