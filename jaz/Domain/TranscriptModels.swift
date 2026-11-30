import Foundation
import os

struct SessionMessagesPayload: Codable, Sendable {
    var session: JazSession
    var messages: [ChatMessage]?
    var activity: [ActivityEntry]?
    @ReadableElements var events: [SessionEvent]? = nil
    var acpMeta: [String: ACPMetaEntry]?
    var acpState: String?
    var acpActiveOperation: String?
    var acpAssistant: String?
    var acpThought: String?
    var acpModes: ACPModeState?
    var acpPlan: [PlanEntry]?
    var acpToolCalls: [ACPToolCall]?
    var acpPermissions: [ACPPermission]?
    var acpError: String?
    var acpChildren: [ACPJobSnapshot]?
    var hasEarlier: Bool?
    var beforeMessageSeq: Int?
    var beforeEventSeq: Int?
    var historyRevision: Int?
    var latestEventSeq: Int?
    var oldestSeq: Int?
    var serverHead: Int?
    var replayCursor: Int?
    var lastSeq: Int?

    nonisolated var checkpoint: Int? { replayCursor ?? lastSeq ?? latestEventSeq }

    enum CodingKeys: String, CodingKey {
        case session
        case messages
        case activity
        case events
        case acpMeta = "acp_meta"
        case acpState = "acp_state"
        case acpActiveOperation = "acp_active_operation"
        case acpAssistant = "acp_assistant"
        case acpThought = "acp_thought"
        case acpModes = "acp_modes"
        case acpPlan = "acp_plan"
        case acpToolCalls = "acp_tool_calls"
        case acpPermissions = "acp_permissions"
        case acpError = "acp_error"
        case acpChildren = "acp_children"
        case hasEarlier = "has_earlier"
        case beforeMessageSeq = "before_message_seq"
        case beforeEventSeq = "before_event_seq"
        case historyRevision = "history_revision"
        case latestEventSeq = "latest_event_seq"
        case oldestSeq = "oldest_seq"
        case serverHead = "server_head"
        case replayCursor = "replay_cursor"
        case lastSeq = "last_seq"
    }
}

struct ACPMetaEntry: Codable, Hashable, Sendable {
    var title: String?
    var slug: String?
}

struct ActivityEntry: Codable, Identifiable, Hashable, Sendable {
    var id: String?
    var kind: String
    var text: String?
    var status: String?
    var at: String
}

struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    var seq: Int
    var role: String
    var content: String
    var reasoning: String?
    var blocks: [MessageBlock]
    var reactions: [MessageReaction]?
    var isProvisional = false
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case seq
        case role
        case content
        case reasoning
        case blocks, reactions
        case createdAt = "created_at"
    }

    nonisolated init(
        seq: Int,
        role: String,
        content: String,
        reasoning: String? = nil,
        blocks: [MessageBlock] = [],
        createdAt: String,
        reactions: [MessageReaction]? = nil
    ) {
        self.reactions = reactions
        self.seq = seq
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.blocks = blocks
        self.createdAt = createdAt
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        seq = try container.decode(Int.self, forKey: .seq)
        role = try container.decode(String.self, forKey: .role)
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
        blocks = try container.decodeIfPresent([MessageBlock].self, forKey: .blocks) ?? []
        createdAt = try container.decode(String.self, forKey: .createdAt)
        reactions = try container.decodeIfPresent([MessageReaction].self, forKey: .reactions)
    }

    var id: Int { seq }
}

struct MessageBlock: Codable, Identifiable, Hashable, Sendable {
    var type: String
    var text: String?
    var id: String?
    var name: String?
    var uri: String?
    var mimeType: String?
    var size: Int?
    var serverPath: String?
    var inputJSON: String?
    var result: String?
    var image: ProjectedImage? = nil
    var citations: [ProjectedCitation]? = nil
    var role: String? = nil

    enum CodingKeys: String, CodingKey {
        case type, role
        case text
        case id
        case name
        case uri
        case mimeType = "mime_type"
        case size
        case serverPath = "server_path"
        case inputJSON = "input_json"
        case result
        case image
        case citations
    }

    var stableID: String {
        id ?? [type, name, text, uri, image?.url, image?.path].compactMap { $0 }.joined(separator: ":")
    }
}

struct AttachmentUpload: Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var name: String
    var mimeType: String?
    var size: Int
    var data: Data
}

struct Attachment: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var mimeType: String?
    var size: Int?
    var uri: String?
    var serverPath: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case mimeType = "mime_type"
        case size
        case uri
        case serverPath = "server_path"
    }
}

struct SessionEvent: Codable, Identifiable, Hashable, Sendable {
    var seq: Int? = nil
    var sourceSeq: Int? = nil
    var sessionID: String
    var type: String
    var content: String? = nil
    var acp: ACPEvent? = nil
    var plan: PlanEvent? = nil
    var permission: ACPPermission? = nil
    var presentation: PresentationEvent? = nil
    var at: String
    var projectionKey: String? = nil
    var projectionOp: String? = nil
    var roomMessage: RoomMessageEvent? = nil
    var roomMessageAddress: MessageAddress? = nil
    var messageID: String? = nil
    var reactions: [MessageReaction]? = nil
    var botActivity: BotActivityEvent? = nil
    var loopCreated: LoopCreatedEvent? = nil
    var goal: ThreadGoal? = nil
    var voice: LiveVoiceMessage? = nil

    enum CodingKeys: String, CodingKey {
        case seq
        case sessionID = "session_id"
        case sourceSeq = "source_seq"
        case type
        case content
        case acp
        case plan
        case permission
        case presentation = "artifact"
        case at
        case projectionKey = "projection_key"
        case projectionOp = "projection_op"
        case reactions
        case messageID = "message_id"
        case roomMessage = "room_message"
        case botActivity = "bot_activity"
        case loopCreated = "loop_created"
        case goal, voice
    }

    var id: String {
        if let seq { return "\(sessionID):\(seq)" }
        if let permission { return "\(type):\(permission.id)" }
        if let acp { return "\(type):\(acp.id):\(at)" }
        return "\(sessionID):\(type):\(at)"
    }
}

nonisolated struct LiveVoiceMessage: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var callID: String
    var role: String
    var text: String
    var at: String

    var isFromUser: Bool { role == "user" }
    var transcriptID: String { "voice:\(callID):\(id)" }

    enum CodingKeys: String, CodingKey {
        case id, role, text, at
        case callID = "call_id"
    }
}

struct ACPEvent: Codable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String?
    var parentID: String?
    var agent: String
    var sessionID: String
    var state: String
    var stopReason: String?
    var assistant: String?
    var thought: String?
    var error: String?
    var modes: ACPModeState?
    var plan: [PlanEntry]?
    var toolCalls: [ACPToolCall]?
    var permissions: [ACPPermission]?
    var images: [ProjectedImage]? = nil
    var citations: [ProjectedCitation]? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case parentID = "parent_id"
        case agent
        case sessionID = "session_id"
        case state
        case stopReason = "stop_reason"
        case assistant
        case thought
        case error
        case modes
        case plan
        case toolCalls = "tool_calls"
        case permissions
        case images
        case citations
    }

    nonisolated init(
        id: String,
        slug: String,
        title: String? = nil,
        parentID: String? = nil,
        agent: String = "",
        sessionID: String,
        state: String = "",
        stopReason: String? = nil,
        assistant: String? = nil,
        thought: String? = nil,
        error: String? = nil,
        modes: ACPModeState? = nil,
        plan: [PlanEntry]? = nil,
        toolCalls: [ACPToolCall]? = nil,
        permissions: [ACPPermission]? = nil,
        images: [ProjectedImage]? = nil,
        citations: [ProjectedCitation]? = nil
    ) {
        self.id = id
        self.slug = slug
        self.title = title
        self.parentID = parentID
        self.agent = agent
        self.sessionID = sessionID
        self.state = state
        self.stopReason = stopReason
        self.assistant = assistant
        self.thought = thought
        self.error = error
        self.modes = modes
        self.plan = plan
        self.toolCalls = toolCalls
        self.permissions = permissions
        self.images = images
        self.citations = citations
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        slug = try container.decode(String.self, forKey: .slug)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        parentID = try container.decodeIfPresent(String.self, forKey: .parentID)
        agent = try container.decodeIfPresent(String.self, forKey: .agent) ?? ""
        sessionID = try container.decode(String.self, forKey: .sessionID)
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? ""
        stopReason = try container.decodeIfPresent(String.self, forKey: .stopReason)
        assistant = try container.decodeIfPresent(String.self, forKey: .assistant)
        thought = try container.decodeIfPresent(String.self, forKey: .thought)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        modes = try container.decodeIfPresent(ACPModeState.self, forKey: .modes)
        plan = try container.decodeIfPresent([PlanEntry].self, forKey: .plan)
        toolCalls = try container.decodeIfPresent([ACPToolCall].self, forKey: .toolCalls)
        permissions = try container.decodeIfPresent([ACPPermission].self, forKey: .permissions)
        images = try container.decodeIfPresent([ProjectedImage].self, forKey: .images)
        citations = try container.decodeIfPresent([ProjectedCitation].self, forKey: .citations)
    }
}

struct ACPModeState: Codable, Hashable, Sendable {
    var currentModeID: String?
    var executionModeID: String?
    var planModeID: String?
    var availableModes: [ACPMode]?

    enum CodingKeys: String, CodingKey {
        case currentModeID = "current_mode_id"
        case executionModeID = "execution_mode_id"
        case planModeID = "plan_mode_id"
        case availableModes = "available_modes"
    }
}

struct ACPMode: Codable, Hashable, Sendable {
    var id: String
    var name: String?
    var description: String?
}

struct PlanEvent: Codable, Hashable, Sendable {
    var explanation: String?
    var plan: [PlanEntry]?
    var awaitingApproval: Bool?

    enum CodingKeys: String, CodingKey {
        case explanation
        case plan
        case awaitingApproval = "awaiting_approval"
    }
}

struct PlanEntry: Codable, Identifiable, Hashable, Sendable {
    var content: String
    var status: String?
    var priority: String?

    var id: String { "\(content):\(status ?? ""):\(priority ?? "")" }
}

nonisolated enum JSONValue: Codable, Hashable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case integer(Int)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .object(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    /// The value as JSON text; equal values give the same text.
    var text: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Nil when the text is not JSON.
    init?(text: String) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { return nil }
        self = value
    }

    var string: String? {
        if case let .string(value) = self { value } else { nil }
    }

    var integer: Int? {
        if case let .integer(value) = self { value } else { nil }
    }

    var object: [String: JSONValue]? {
        if case let .object(fields) = self { fields } else { nil }
    }

    var array: [JSONValue]? {
        if case let .array(items) = self { items } else { nil }
    }
}

struct ACPToolCall: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String?
    var status: String?
    var kind: String?
    var toolName: String?
    var content: [ACPToolContent]?
    var locations: [ACPToolLocation]?
    var rawInput: JSONValue?
    var rawOutput: JSONValue?
    var runtime: ACPToolRuntime?
    var startedAt: String?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case status
        case kind
        case toolName = "tool_name"
        case content
        case locations
        case rawInput = "raw_input"
        case rawOutput = "raw_output"
        case runtime
        case startedAt = "started_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        title: String? = nil,
        status: String? = nil,
        kind: String? = nil,
        toolName: String? = nil,
        content: [ACPToolContent]? = nil,
        locations: [ACPToolLocation]? = nil,
        rawInput: JSONValue? = nil,
        rawOutput: JSONValue? = nil,
        runtime: ACPToolRuntime? = nil,
        startedAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.kind = kind
        self.toolName = toolName
        self.content = content
        self.locations = locations
        self.rawInput = rawInput
        self.rawOutput = rawOutput
        self.runtime = runtime
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }
}

struct ACPToolContent: Codable, Hashable, Sendable {
    var type: String
    var text: String? = nil
    var uri: String? = nil
    var title: String? = nil
    var path: String? = nil
    var oldText: String? = nil
    var newText: String? = nil

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case uri
        case title
        case path
        case oldText = "old_text"
        case newText = "new_text"
    }
}

struct ACPToolLocation: Codable, Hashable, Sendable {
    var path: String
    var line: Int?
}

struct ACPToolRuntime: Codable, Hashable, Sendable {
    var terminalID: String?
    var terminalCWD: String?
    var parentToolUseID: String?
    var elapsedTimeSeconds: Double?
    var terminalOutput: String? = nil
    var terminalOutputAt: String?
    var terminalExitCode: Int?
    var terminalExitSignal: String?

    enum CodingKeys: String, CodingKey {
        case terminalID = "terminal_id"
        case terminalCWD = "terminal_cwd"
        case parentToolUseID = "parent_tool_use_id"
        case elapsedTimeSeconds = "elapsed_time_seconds"
        case terminalOutput = "terminal_output"
        case terminalOutputAt = "terminal_output_at"
        case terminalExitCode = "terminal_exit_code"
        case terminalExitSignal = "terminal_exit_signal"
    }
}

struct ACPPermission: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var sessionID: String?
    var title: String?
    var content: String?
    var toolCallID: String?
    var options: [ACPPermissionOption]?
    var locations: [ACPPermissionLocation]?
    var questions: [ACPQuestion]?
    var status: String?
    var selectedOptionID: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sessionID = "session_id"
        case title
        case content
        case toolCallID = "tool_call_id"
        case options
        case locations
        case questions
        case status
        case selectedOptionID = "selected_option_id"
    }
}

struct ACPPermissionOption: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var kind: String?
}

struct ACPPermissionLocation: Codable, Hashable, Sendable {
    var path: String
    var line: Int?
}

struct ACPQuestion: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var header: String?
    var question: String
    var isOther: Bool?
    var isSecret: Bool?
    var options: [ACPQuestionOption]?

    enum CodingKeys: String, CodingKey {
        case id
        case header
        case question
        case isOther = "is_other"
        case isSecret = "is_secret"
        case options
    }
}

struct ACPQuestionOption: Codable, Hashable, Sendable {
    var label: String
    var description: String?
}

/// What the backend showed in the thread, as desktop's `PresentationEvent`:
/// an artifact or a map drawn inline, or a plugin view or canvas desktop
/// opens in its side panel.
struct PresentationEvent: Codable, Hashable, Sendable {
    private static let artifactKind = "artifact"
    private static let pluginViewKind = "plugin-view"
    private static let canvasKind = "canvas"
    private static let mapKind = "map"

    /// What a presentation draws in the transcript.
    enum Surface {
        case artifact(ArtifactEvent)
        /// A plugin's view that follows a file, which desktop opens in its
        /// side panel.
        case view(PluginView)
        case canvas
        /// Places the agent showed, drawn inline with the answer.
        case map(PlaceMap)
    }

    var kind: String
    /// Jaz accepted it for the person's chat. A bot's chat shows only these;
    /// what a bot showed while answering another bot stays out.
    var presented: Bool?
    var artifact: ArtifactEvent?
    var view: PluginView?
    var map: PlaceMap?

    enum CodingKeys: String, CodingKey {
        case kind
        case presented
        case artifact
        case view
        case map
    }

    /// Nil for a kind this build does not know, or one it cannot draw.
    var surface: Surface? {
        switch kind {
        case Self.artifactKind: artifact.map(Surface.artifact)
        case Self.pluginViewKind: view.map(Surface.view)
        case Self.canvasKind: .canvas
        case Self.mapKind: map.map(Surface.map)
        default: nil
        }
    }
}

extension PresentationEvent {
    private enum LegacyKeys: String, CodingKey {
        case file
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        presented = try? container.decodeIfPresent(Bool.self, forKey: .presented)
        if let kind = try container.decodeIfPresent(String.self, forKey: .kind) {
            // Only the kind's own payload is read, and one this build cannot
            // read leaves the presentation without a surface. A kind from a
            // newer backend is skipped whatever it carries.
            self.kind = kind
            switch kind {
            case Self.artifactKind: artifact = try? container.decodeIfPresent(ArtifactEvent.self, forKey: .artifact)
            case Self.pluginViewKind: view = try? container.decodeIfPresent(PluginView.self, forKey: .view)
            case Self.mapKind: map = try? container.decodeIfPresent(PlaceMap.self, forKey: .map)
            default: break
            }
            return
        }
        // Backends before the presentation kinds sent the artifact's own
        // fields here, and told a canvas or a plugin view apart by them.
        let flat = try ArtifactEvent(from: decoder)
        let file = try decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(String.self, forKey: .file)
        if flat.artifactType == Self.canvasKind {
            kind = Self.canvasKind
        } else if file?.isEmpty == false {
            kind = Self.pluginViewKind
            view = file.map { PluginView(title: flat.title, widgetCode: flat.widgetCode, file: $0) }
        } else {
            kind = Self.artifactKind
            artifact = flat
        }
    }
}

/// One of a plugin's own views, drawing a JSON file in the thread's folder.
struct PluginView: Codable, Hashable, Sendable {
    /// `<plugin>/<view>`. A view stored before views named their owner has
    /// none: it still draws, but cannot save state or open a sibling.
    var reference: String?
    var title: String
    var widgetCode: String
    var file: String

    enum CodingKeys: String, CodingKey {
        case reference
        case title
        case widgetCode = "widget_code"
        case file
    }
}

struct ArtifactEvent: Codable, Hashable, Sendable {
    var title: String
    var widgetCode: String
    var loadingMessages: [String]?
    var artifactType: String?
    var bytes: Int?
    /// What a plugin's view draws when it is shown as a card.
    var data: JSONValue?

    enum CodingKeys: String, CodingKey {
        case title
        case widgetCode = "widget_code"
        case loadingMessages = "loading_messages"
        case artifactType = "artifact_type"
        case bytes
        case data
    }
}

struct ACPJobSnapshot: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String?
    var parentID: String?
    var acpAgent: String
    var acpSession: String
    var state: String
    var stopReason: String?
    var assistant: String?
    var thought: String?
    var error: String?
    var modes: ACPModeState?
    var plan: [PlanEntry]?
    var toolCalls: [ACPToolCall]?
    var permissions: [ACPPermission]?
    var parentVisible: Bool?
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case parentID = "parent_id"
        case acpAgent = "acp_agent"
        case acpSession = "acp_session"
        case state
        case stopReason = "stop_reason"
        case assistant
        case thought
        case error
        case modes
        case plan
        case toolCalls = "tool_calls"
        case permissions
        case parentVisible = "parent_visible"
        case updatedAt = "updated_at"
    }
}

struct CreateSessionRequest: Encodable, Sendable {
    var title: String?
    var runtime: String?
    var agent: String?
    var directory: String?
    var worktree: Bool?
    var modelProvider: String?
    var model: String?
    var reasoningEffort: String?
    var spaceID: String?
    // Only the canonical Cloud create endpoint encodes these options.
    var openingTurn: OpeningTurn? = nil
    var creationID: String? = nil

    enum CodingKeys: String, CodingKey {
        case title
        case runtime
        case agent
        case directory
        case worktree
        case modelProvider = "model_provider"
        case model
        case reasoningEffort = "reasoning_effort"
        case spaceID = "space_id"
    }
}

struct OpeningTurn: Encodable, Sendable {
    var text: String
    var images: [Image]?
    var requireSandbox: Bool? = nil

    struct Image: Encodable, Sendable {
        var mediaType: String
        var base64: Data

        enum CodingKeys: String, CodingKey {
            case mediaType = "media_type"
            case base64
        }
    }

    enum CodingKeys: String, CodingKey {
        case text, images
        case requireSandbox = "require_sandbox"
    }
}

struct SendMessageRequest: Encodable, Sendable {
    var message: String
    var attachmentIDs: [String]?
    var planRequested: Bool?
    var voice: Bool?
    /// Names this send to a server that can tell a repeat from a new
    /// message, so sending it again after a lost answer stores it once.
    /// Jaz Cloud does; a local server is not sent it.
    var clientRequestID: String? = nil
    var contexts: [MessageReply]? = nil

    enum CodingKeys: String, CodingKey {
        case message, contexts
        case attachmentIDs = "attachment_ids"
        case planRequested = "plan_requested"
        case voice
    }
}

struct AgentStreamEvent: Decodable, Sendable {
    var type: String
    var delta: String? = nil
    var reasoning: String? = nil
    var toolCall: ToolCallJSON? = nil
    var toolName: String? = nil
    var result: String? = nil
    var error: String? = nil
    var at: String? = nil

    enum CodingKeys: String, CodingKey {
        case type
        case delta
        case reasoning
        case toolCall = "tool_call"
        case toolName = "tool_name"
        case result
        case error
        case at
    }
}

struct ToolCallJSON: Decodable, Hashable, Sendable {
    var id: String
    var type: String
    var function: ToolCallFunction
}

struct ToolCallFunction: Decodable, Hashable, Sendable {
    var name: String
    var arguments: String
}

struct InteractiveResponseRequest: Encodable, Sendable {
    var requestID: String?
    var optionID: String?
    var text: String?
    var planRequested: Bool?
    var parentVisible: Bool?
    var answers: [String: InteractiveAnswerValue]?

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case optionID = "option_id"
        case text
        case planRequested = "plan_requested"
        case parentVisible = "parent_visible"
        case answers
    }
}

struct InteractiveAnswerValue: Encodable, Sendable {
    var answers: [String]
}

struct OKResponse: Decodable, Sendable {
    var ok: Bool
}

nonisolated enum ISODate {
    private struct Formatters: @unchecked Sendable {
        let fractional: ISO8601DateFormatter
        let plain: ISO8601DateFormatter
    }

    private static let formatterLock = OSAllocatedUnfairLock<Formatters>(initialState: {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return Formatters(fractional: fractional, plain: plain)
    }())

    private enum RFC3339ParseResult {
        case parsed(Date)
        case invalidCalendarDate
        case unsupportedFormat
    }

    static func parse(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else {
            return nil
        }
        switch parseRFC3339Fast(value) {
        case let .parsed(date):
            return date
        case .invalidCalendarDate:
            return nil
        case .unsupportedFormat:
            return formatterLock.withLock { formatters in
                formatters.fractional.date(from: value) ?? formatters.plain.date(from: value)
            }
        }
    }

    /// A set time: Go writes an unset time as year 1, which counts as none.
    static func time(_ value: String?) -> Date? {
        parse(value).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    }

    static func format(_ date: Date) -> String {
        formatterLock.withLock { formatters in
            formatters.plain.string(from: date)
        }
    }

    /// The later of two timestamps: `candidate` unless `current` is known
    /// to come after it.
    static func later(_ current: String, _ candidate: String) -> String {
        guard let currentDate = parse(current),
              let candidateDate = parse(candidate)
        else {
            return candidate
        }
        return candidateDate >= currentDate ? candidate : current
    }

    static func formatFractional(_ date: Date = Date()) -> String {
        formatterLock.withLock { formatters in
            formatters.fractional.string(from: date)
        }
    }

    /// Zero-allocation, thread-safe RFC3339 parser covering Go / Postgres / JSON
    /// timestamps (`YYYY-MM-DDTHH:MM:SS[.fff...](Z|+HH:MM|-HH:MM)`).
    private static func parseRFC3339Fast(_ string: String) -> RFC3339ParseResult {
        let bytes = Array(string.utf8)
        let count = bytes.count
        guard count >= 20 else {
            return .unsupportedFormat
        }
        guard bytes[4] == 45, bytes[7] == 45,
              bytes[10] == 84 || bytes[10] == 116 || bytes[10] == 32,
              bytes[13] == 58, bytes[16] == 58
        else {
            return .unsupportedFormat
        }
        guard let year = parseDigits(bytes, start: 0, length: 4),
              let month = parseDigits(bytes, start: 5, length: 2),
              let day = parseDigits(bytes, start: 8, length: 2),
              let hour = parseDigits(bytes, start: 11, length: 2),
              let minute = parseDigits(bytes, start: 14, length: 2),
              let second = parseDigits(bytes, start: 17, length: 2)
        else {
            return .unsupportedFormat
        }
        guard (1...12).contains(month),
              (1...daysInMonth(year: year, month: month)).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...60).contains(second)
        else {
            return .invalidCalendarDate
        }

        var index = 19
        var fractionalSeconds = 0.0
        if index < count && bytes[index] == 46 {
            index += 1
            var digits = 0
            var fraction = 0
            var scale = 1.0
            while index < count {
                let byte = bytes[index]
                guard byte >= 48 && byte <= 57 else {
                    break
                }
                if digits < 9 {
                    fraction = fraction * 10 + Int(byte - 48)
                    scale *= 10.0
                    digits += 1
                }
                index += 1
            }
            guard digits > 0 else {
                return .unsupportedFormat
            }
            fractionalSeconds = Double(fraction) / scale
        }

        guard index < count else {
            return .unsupportedFormat
        }
        let tzOffsetSeconds: Int
        let tzByte = bytes[index]
        if tzByte == 90 || tzByte == 122 {
            guard index + 1 == count else {
                return .unsupportedFormat
            }
            tzOffsetSeconds = 0
        } else if tzByte == 43 || tzByte == 45 {
            guard index + 6 == count,
                  bytes[index + 3] == 58,
                  let tzHour = parseDigits(bytes, start: index + 1, length: 2),
                  let tzMinute = parseDigits(bytes, start: index + 4, length: 2),
                  (0...23).contains(tzHour),
                  (0...59).contains(tzMinute)
            else {
                return .unsupportedFormat
            }
            let sign = tzByte == 43 ? 1 : -1
            tzOffsetSeconds = sign * (tzHour * 3600 + tzMinute * 60)
        } else {
            return .unsupportedFormat
        }

        let days = daysSinceUnixEpoch(year: year, month: month, day: day)
        let wholeSeconds = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second) - Int64(tzOffsetSeconds)
        return .parsed(Date(timeIntervalSince1970: Double(wholeSeconds) + fractionalSeconds))
    }

    private static func parseDigits(_ bytes: [UInt8], start: Int, length: Int) -> Int? {
        var result = 0
        for offset in 0..<length {
            let byte = bytes[start + offset]
            guard byte >= 48 && byte <= 57 else {
                return nil
            }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    /// Howard Hinnant's civil-from-days inverse: exact Gregorian days since 1970-01-01.
    private static func daysSinceUnixEpoch(year: Int, month: Int, day: Int) -> Int64 {
        let adjustedYear = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yearOfEra = adjustedYear - era * 400
        let monthIndex = Int64(month + (month > 2 ? -3 : 9))
        let dayOfYear = (153 * monthIndex + 2) / 5 + Int64(day) - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}

extension ChatMessage {
    /// What the message says: its text blocks, or its content when it has none.
    var displayText: String {
        let blockText = blocks
            .filter { $0.type == "text" }
            .compactMap { $0.text?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return blockText.isEmpty ? content : blockText
    }
}
