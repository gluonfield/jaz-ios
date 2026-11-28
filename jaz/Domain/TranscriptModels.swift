import Foundation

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
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case seq
        case role
        case content
        case reasoning
        case blocks
        case createdAt = "created_at"
    }

    nonisolated init(
        seq: Int,
        role: String,
        content: String,
        reasoning: String? = nil,
        blocks: [MessageBlock] = [],
        createdAt: String
    ) {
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
    }

    var id: Int { seq }
}

struct ProjectedImage: Codable, Hashable, Sendable {
    var url: String?
    var mediaType: String?
    var base64: String?
    var detail: String?
    var path: String?
    var omittedBase64: Bool?
    var base64Bytes: Int?

    enum CodingKeys: String, CodingKey {
        case url
        case mediaType = "media_type"
        case base64
        case detail
        case path
        case omittedBase64 = "omitted_base64"
        case base64Bytes = "base64_bytes"
    }

    var displayName: String {
        if let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return (path as NSString).lastPathComponent
        }
        if let url = url?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = URL(string: url),
           !parsed.lastPathComponent.isEmpty,
           parsed.lastPathComponent != "/" {
            return parsed.lastPathComponent
        }
        return "Image"
    }

    func transcriptImageSource(sessionID: String?) -> TranscriptImageSource? {
        if let base64 = base64?.trimmingCharacters(in: .whitespacesAndNewlines), !base64.isEmpty {
            let mime = mediaType?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedMime = (mime?.isEmpty == false ? mime : nil) ?? "image/png"
            return .dataURI("data:\(resolvedMime);base64,\(base64)")
        }
        if let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            if rawURL.lowercased().hasPrefix("data:") {
                return .dataURI(rawURL)
            }
            if let parsed = URL(string: rawURL),
               let scheme = parsed.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                return .webImage(parsed)
            }
        }
        if let path = path?.trimmingCharacters(in: .whitespacesAndNewlines),
           !path.isEmpty,
           let sessionID,
           !sessionID.isEmpty {
            return .sessionFile(sessionID: sessionID, path: path)
        }
        return nil
    }
}

struct ProjectedCitation: Codable, Hashable, Sendable {
    var type: String?
    var url: String?
    var title: String?
    var citedText: String?

    enum CodingKeys: String, CodingKey {
        case type
        case url
        case title
        case citedText = "cited_text"
    }

    var displayLabel: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = URL(string: rawURL),
           let host = parsed.host,
           !host.isEmpty {
            return host
        }
        return url ?? "Source"
    }

    var webURL: URL? {
        guard let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = URL(string: rawURL),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return parsed
    }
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

    enum CodingKeys: String, CodingKey {
        case type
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
    var botActivity: BotActivityEvent? = nil
    var loopCreated: LoopCreatedEvent? = nil
    var goal: ThreadGoal? = nil

    enum CodingKeys: String, CodingKey {
        case seq
        case sessionID = "session_id"
        case type
        case content
        case acp
        case plan
        case permission
        case presentation = "artifact"
        case at
        case projectionKey = "projection_key"
        case projectionOp = "projection_op"
        case roomMessage = "room_message"
        case botActivity = "bot_activity"
        case loopCreated = "loop_created"
        case goal
    }

    var id: String {
        if let seq { return "\(sessionID):\(seq)" }
        if let permission { return "\(type):\(permission.id)" }
        if let acp { return "\(type):\(acp.id):\(at)" }
        return "\(sessionID):\(type):\(at)"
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
    var artifact: ArtifactEvent?
    var view: PluginView?
    var map: PlaceMap?

    enum CodingKeys: String, CodingKey {
        case kind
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

struct SendMessageRequest: Encodable, Sendable {
    var message: String
    var attachmentIDs: [String]?
    var planRequested: Bool?
    var voice: Bool?
    /// Names this send to a server that can tell a repeat from a new
    /// message, so sending it again after a lost answer stores it once.
    /// Jaz Cloud does; a local server is not sent it.
    var clientRequestID: String? = nil

    enum CodingKeys: String, CodingKey {
        case message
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
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        return fractional.date(from: value) ?? plain.date(from: value)
    }

    /// A set time: Go writes an unset time as year 1, which counts as none.
    static func time(_ value: String?) -> Date? {
        parse(value).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    }

    static func format(_ date: Date) -> String {
        plain.string(from: date)
    }

    /// The later of two timestamps: `candidate` unless `current` is known
    /// to come after it.
    static func later(_ current: String, _ candidate: String) -> String {
        guard let currentDate = parse(current),
              let candidateDate = parse(candidate)
        else { return candidate }
        return candidateDate >= currentDate ? candidate : current
    }

    static func formatFractional(_ date: Date = Date()) -> String {
        fractional.string(from: date)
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
