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
    var parentThreadID: String?
    var runID: String?
    var visibility: String?
    var sourceType: String?
    var sourceID: String?
    var title: String
    var status: String
    var turnEpoch: Int?
    var openingTurnID: String?
    var lastSeq: Int?
    var latestEventSeq: Int?
    var modelProfileID: String?
    var model: String?
    var reasoningEffort: String?
    var runtimeRefJSON: String?
    var runtimeRef: RuntimeRef?
    var pinned: Bool?
    var archived: Bool?
    var unread: Bool?
    var personalSourcesEnabled: Bool?
    var userState: CloudThreadUserState?
    var createdAt: String?
    var updatedAt: String
    var lastAttentionAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case orgID = "org_id"
        case ownerUserID = "owner_user_id"
        case spaceID = "space_id"
        case parentThreadID = "parent_thread_id"
        case runID = "run_id"
        case visibility
        case sourceType = "source_type"
        case sourceID = "source_id"
        case title
        case status
        case turnEpoch = "turn_epoch"
        case openingTurnID = "opening_turn_id"
        case lastSeq = "last_seq"
        case latestEventSeq = "latest_event_seq"
        case modelProfileID = "model_profile_id"
        case model
        case reasoningEffort = "reasoning_effort"
        case runtimeRefJSON = "runtime_ref_json"
        case runtimeRef = "runtime_ref"
        case pinned
        case archived
        case unread
        case personalSourcesEnabled = "personal_sources_enabled"
        case userState = "user_state"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastAttentionAt = "last_attention_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        orgID = try container.decodeIfPresent(String.self, forKey: .orgID)
        ownerUserID = try container.decodeIfPresent(String.self, forKey: .ownerUserID)
        let rawSpaceID = try container.decodeIfPresent(String.self, forKey: .spaceID)
        spaceID = rawSpaceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawSpaceID : nil
        let rawParentID = try container.decodeIfPresent(String.self, forKey: .parentThreadID)
        parentThreadID = rawParentID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawParentID : nil
        runID = try container.decodeIfPresent(String.self, forKey: .runID)
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        sourceType = try container.decodeIfPresent(String.self, forKey: .sourceType)
        sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        turnEpoch = try container.decodeIfPresent(Int.self, forKey: .turnEpoch)
        openingTurnID = try container.decodeIfPresent(String.self, forKey: .openingTurnID)
        lastSeq = try container.decodeIfPresent(Int.self, forKey: .lastSeq)
        latestEventSeq = try container.decodeIfPresent(Int.self, forKey: .latestEventSeq)
        modelProfileID = try container.decodeIfPresent(String.self, forKey: .modelProfileID)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort)
        var decodedRuntimeRef = try? container.decodeIfPresent(RuntimeRef.self, forKey: .runtimeRef)
        if container.contains(.runtimeRefJSON) {
            if let rawString = (try? container.decodeIfPresent(String.self, forKey: .runtimeRefJSON)) ?? nil {
                runtimeRefJSON = rawString
            } else if let rawObject = (try? container.decodeIfPresent(RuntimeRef.self, forKey: .runtimeRefJSON)) ?? nil {
                runtimeRefJSON = nil
                if decodedRuntimeRef == nil {
                    decodedRuntimeRef = rawObject
                }
            } else if let rawValue = (try? container.decodeIfPresent(JSONValue.self, forKey: .runtimeRefJSON)) ?? nil,
                      rawValue != .null {
                runtimeRefJSON = rawValue.text
            } else {
                runtimeRefJSON = nil
            }
        } else {
            runtimeRefJSON = nil
        }
        runtimeRef = decodedRuntimeRef
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned)
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived)
        unread = try container.decodeIfPresent(Bool.self, forKey: .unread)
        personalSourcesEnabled = try container.decodeIfPresent(Bool.self, forKey: .personalSourcesEnabled)
        userState = try container.decodeIfPresent(CloudThreadUserState.self, forKey: .userState)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? createdAt ?? ""
        lastAttentionAt = try container.decodeIfPresent(String.self, forKey: .lastAttentionAt)
    }

    var effectivePinned: Bool {
        userState?.pinned ?? pinned ?? false
    }

    var effectiveArchived: Bool {
        userState?.archived ?? archived ?? false
    }

    var effectiveLastSeq: Int? {
        latestEventSeq ?? lastSeq
    }

    var effectiveUnread: Bool? {
        if let unread {
            return unread
        }
        guard let seq = effectiveLastSeq, let lastReadSeq = userState?.lastReadSeq else { return nil }
        return seq > lastReadSeq
    }

    var isBotThread: Bool {
        sourceType == "bot"
    }

    /// True for non-chat sourced threads (bots, routine runs, native MCP contexts)
    /// that must stay out of the main Chats list, matching Local `JazSession.isSourced`.
    var isSourced: Bool {
        !(sourceType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    var parsedRuntimeRef: RuntimeRef? {
        if let runtimeRef {
            return runtimeRef
        }
        guard let raw = runtimeRefJSON?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let data = raw.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(RuntimeRef.self, from: data)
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
    var environmentID: String? = nil
    var gitRepos: [ThreadGitRepoInput]? = nil
    var executorTarget: String? = nil
    var deviceGrantID: String? = nil
    var personalSourcesEnabled: Bool? = nil
    var initialMessage: OpeningTurn? = nil
    var idempotencyKey: String? = nil
    var clientMessageID: String? = nil

    enum CodingKeys: String, CodingKey {
        case title
        case initialMessage = "initial_message"
        case idempotencyKey = "idempotency_key"
        case clientMessageID = "client_message_id"
        case spaceID = "space_id"
        case modelProfileID = "model_profile_id"
        case model
        case reasoningEffort = "reasoning_effort"
        case environmentID = "environment_id"
        case gitRepos = "git_repos"
        case executorTarget = "executor_target"
        case deviceGrantID = "device_grant_id"
        case personalSourcesEnabled = "personal_sources_enabled"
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

nonisolated struct CloudTurnUploadInput: Encodable, Equatable, Sendable {
    var id: String
    var path: String? = nil
    var name: String? = nil
}

nonisolated struct CloudCreateTurnRequest: Encodable, Sendable {
    var text: String
    var clientRequestID: String
    var uploads: [CloudTurnUploadInput]? = nil
    var contexts: [MessageReply]? = nil

    enum CodingKeys: String, CodingKey {
        case text
        case clientRequestID = "client_request_id"
        case uploads, contexts
    }
}

nonisolated struct CloudCreateTurnResponse: Decodable, Equatable, Sendable {
    var turn: CloudTurn
    var replayed: Bool?
    var queued: Bool?
}

nonisolated struct CloudThreadQueue: Codable, Sendable {
    var queue: [Item]

    init(queue: [Item] = []) {
        self.queue = queue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        queue = try container.decodeIfPresent([Item].self, forKey: .queue) ?? []
    }

    struct Item: Codable, Hashable, Sendable {
        var id: String
        var message: Message
        var clientRequestID: String?

        enum CodingKeys: String, CodingKey {
            case id, message
            case clientRequestID = "client_request_id"
        }

        struct Message: Codable, Hashable, Sendable {
            var text: String?
            var attachments: [Attachment]?
            var contexts: [JSONValue]?

            init(text: String? = nil, attachments: [Attachment]? = nil, contexts: [JSONValue]? = nil) {
                self.text = text
                self.attachments = attachments
                self.contexts = contexts
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                text = try container.decodeIfPresent(String.self, forKey: .text)
                if let decodedAttachments = try? container.decodeIfPresent(ReadableElements<Attachment>.self, forKey: .attachments)?.wrappedValue {
                    attachments = decodedAttachments
                } else {
                    attachments = nil
                }
                contexts = try? container.decodeIfPresent([JSONValue].self, forKey: .contexts)
            }
        }

        init(id: String, message: Message = Message(), clientRequestID: String? = nil) {
            self.id = id
            self.message = message
            self.clientRequestID = clientRequestID
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            message = (try? container.decodeIfPresent(Message.self, forKey: .message)) ?? Message()
            clientRequestID = try container.decodeIfPresent(String.self, forKey: .clientRequestID)
        }

        var prompt: QueuedMessage? {
            QueuedMessage(
                id: id, text: message.text ?? "", attachmentIDs: message.attachments?.map(\.id),
                contexts: message.contexts, clientRequestID: clientRequestID
            ).normalized
        }
    }

    var prompts: [QueuedMessage] { queue.compactMap(\.prompt) }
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

nonisolated struct CloudModelEntry: Decodable, Equatable, Sendable {
    var value: String
    var label: String
    var aliases: [String]?
    var contextLength: Int?
    var openRouterID: String?
    var reasoning: ModelReasoningCapabilities?

    enum CodingKeys: String, CodingKey {
        case value
        case label
        case aliases
        case contextLength = "context_length"
        case openRouterID = "openrouter_id"
        case reasoning
    }

    init(
        value: String,
        label: String? = nil,
        aliases: [String]? = nil,
        contextLength: Int? = nil,
        openRouterID: String? = nil,
        reasoning: ModelReasoningCapabilities? = nil
    ) {
        self.value = value
        self.label = label ?? Self.defaultLabel(for: value)
        self.aliases = aliases
        self.contextLength = contextLength
        self.openRouterID = openRouterID
        self.reasoning = reasoning
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            value = trimmed
            label = Self.defaultLabel(for: trimmed)
            aliases = nil
            contextLength = nil
            openRouterID = nil
            reasoning = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawValue = try container.decode(String.self, forKey: .value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        value = rawValue
        let rawLabel = try container.decodeIfPresent(String.self, forKey: .label)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        label = (rawLabel?.isEmpty == false ? rawLabel : nil) ?? Self.defaultLabel(for: rawValue)
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases)
        contextLength = try container.decodeIfPresent(Int.self, forKey: .contextLength)
        openRouterID = try container.decodeIfPresent(String.self, forKey: .openRouterID)
        reasoning = try container.decodeIfPresent(ModelReasoningCapabilities.self, forKey: .reasoning)
    }

    static func defaultLabel(for value: String) -> String {
        if let slash = value.lastIndex(of: "/"), slash < value.index(before: value.endIndex) {
            return String(value[value.index(after: slash)...])
        }
        return value
    }
}

nonisolated struct CloudModelProfile: Decodable, Equatable, Sendable {
    var profileID: String
    var provider: String
    var displayName: String
    var agent: String?
    var baseURL: String?
    var defaultModel: String?
    var models: [CloudModelEntry]?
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profileID = try container.decode(String.self, forKey: .profileID)
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL)
        defaultModel = try container.decodeIfPresent(String.self, forKey: .defaultModel)
        models = try container.decodeIfPresent([CloudModelEntry].self, forKey: .models)
        defaultEffort = try container.decodeIfPresent(String.self, forKey: .defaultEffort)
    }
}

nonisolated struct CloudModelsResponse: Decodable, Sendable {
    var models: [CloudModelProfile]?

    enum CodingKeys: String, CodingKey {
        case models
        case profiles
        case modelProfiles = "model_profiles"
    }

    init(models: [CloudModelProfile]?) {
        self.models = models
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let bare = try? single.decode([CloudModelProfile].self) {
            models = bare
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decoded = try container.decodeIfPresent([CloudModelProfile].self, forKey: .models) {
            models = decoded
        } else if let decoded = try container.decodeIfPresent([CloudModelProfile].self, forKey: .profiles) {
            models = decoded
        } else {
            models = try container.decodeIfPresent([CloudModelProfile].self, forKey: .modelProfiles)
        }
    }
}

typealias CloudSpace = JazProject

nonisolated struct CloudSpacesResponse: Decodable, Sendable {
    var spaces: [JazProject]?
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
