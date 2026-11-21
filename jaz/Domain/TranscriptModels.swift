import Foundation
import os

private let transcriptDecodingLog = Logger(subsystem: "jaz.ios", category: "TranscriptDecoding")

struct SessionMessagesPayload: Codable, Sendable {
    var session: JazSession
    var messages: [ChatMessage]?
    var activity: [ActivityEntry]?
    var events: [SessionEvent]?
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

extension SessionMessagesPayload {
    /// Reads a page whose events this build may not all understand. The live
    /// stream already skips an event it cannot read, so history does too: a
    /// shape newer than the app costs that one row, never the whole thread.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session = try container.decode(JazSession.self, forKey: .session)
        messages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages)
        activity = try container.decodeIfPresent([ActivityEntry].self, forKey: .activity)
        events = try container.decodeIfPresent(ReadableElements<SessionEvent>.self, forKey: .events)?.elements
        acpMeta = try container.decodeIfPresent([String: ACPMetaEntry].self, forKey: .acpMeta)
        acpState = try container.decodeIfPresent(String.self, forKey: .acpState)
        acpActiveOperation = try container.decodeIfPresent(String.self, forKey: .acpActiveOperation)
        acpAssistant = try container.decodeIfPresent(String.self, forKey: .acpAssistant)
        acpThought = try container.decodeIfPresent(String.self, forKey: .acpThought)
        acpModes = try container.decodeIfPresent(ACPModeState.self, forKey: .acpModes)
        acpPlan = try container.decodeIfPresent([PlanEntry].self, forKey: .acpPlan)
        acpToolCalls = try container.decodeIfPresent([ACPToolCall].self, forKey: .acpToolCalls)
        acpPermissions = try container.decodeIfPresent([ACPPermission].self, forKey: .acpPermissions)
        acpError = try container.decodeIfPresent(String.self, forKey: .acpError)
        acpChildren = try container.decodeIfPresent([ACPJobSnapshot].self, forKey: .acpChildren)
        hasEarlier = try container.decodeIfPresent(Bool.self, forKey: .hasEarlier)
        beforeMessageSeq = try container.decodeIfPresent(Int.self, forKey: .beforeMessageSeq)
        beforeEventSeq = try container.decodeIfPresent(Int.self, forKey: .beforeEventSeq)
        historyRevision = try container.decodeIfPresent(Int.self, forKey: .historyRevision)
        latestEventSeq = try container.decodeIfPresent(Int.self, forKey: .latestEventSeq)
    }
}

/// The elements of a JSON array this build can read, in order.
private struct ReadableElements<Element: Decodable>: Decodable {
    var elements: [Element] = []

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            do {
                elements.append(try container.decode(Element.self))
            } catch let error as DecodingError {
                // A failed decode leaves the container on the same element.
                _ = try container.decode(UnreadElement.self)
                transcriptDecodingLog.error("skipped \(String(describing: Element.self), privacy: .public): \(error.fieldDescription, privacy: .public)")
            }
        }
    }
}

private struct UnreadElement: Decodable {}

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
    }

    var stableID: String {
        id ?? [type, name, text, uri].compactMap { $0 }.joined(separator: ":")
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
    var seq: Int?
    var sessionID: String
    var type: String
    var content: String?
    var acp: ACPEvent?
    var plan: PlanEvent?
    var permission: ACPPermission?
    var presentation: PresentationEvent?
    var at: String
    var projectionKey: String?
    var projectionOp: String?
    var roomMessage: RoomMessageEvent?
    var botActivity: BotActivityEvent?
    var loopCreated: LoopCreatedEvent?
    var goal: ThreadGoal?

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

enum JSONValue: Codable, Hashable, Sendable {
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
    var text: String?
    var uri: String?
    var title: String?
    var path: String?
    var oldText: String?
    var newText: String?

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
    var terminalOutputAt: String?
    var terminalExitCode: Int?
    var terminalExitSignal: String?

    enum CodingKeys: String, CodingKey {
        case terminalID = "terminal_id"
        case terminalCWD = "terminal_cwd"
        case parentToolUseID = "parent_tool_use_id"
        case elapsedTimeSeconds = "elapsed_time_seconds"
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
/// an artifact drawn inline, or a plugin view or canvas desktop opens in its
/// side panel.
struct PresentationEvent: Codable, Hashable, Sendable {
    static let artifactKind = "artifact"
    static let pluginViewKind = "plugin-view"
    static let canvasKind = "canvas"

    var kind: String
    var artifact: ArtifactEvent?
    var view: PluginView?

    enum CodingKeys: String, CodingKey {
        case kind
        case artifact
        case view
    }

    /// The name desktop gives the side-panel button for a view or a canvas.
    var panelTitle: String? {
        switch kind {
        case Self.canvasKind: "Canvas"
        case Self.pluginViewKind: view?.title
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
            self.kind = kind
            artifact = try container.decodeIfPresent(ArtifactEvent.self, forKey: .artifact)
            view = try container.decodeIfPresent(PluginView.self, forKey: .view)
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
            view = PluginView(title: flat.title)
        } else {
            kind = Self.artifactKind
            artifact = flat
        }
    }
}

struct PluginView: Codable, Hashable, Sendable {
    var title: String
}

struct ArtifactEvent: Codable, Hashable, Sendable {
    var title: String
    var widgetCode: String
    var loadingMessages: [String]?
    var artifactType: String?
    var bytes: Int?

    enum CodingKeys: String, CodingKey {
        case title
        case widgetCode = "widget_code"
        case loadingMessages = "loading_messages"
        case artifactType = "artifact_type"
        case bytes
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

    enum CodingKeys: String, CodingKey {
        case title
        case runtime
        case agent
        case directory
        case worktree
        case modelProvider = "model_provider"
        case model
        case reasoningEffort = "reasoning_effort"
    }
}

struct SendMessageRequest: Encodable, Sendable {
    var message: String
    var attachmentIDs: [String]?
    var planRequested: Bool?
    var voice: Bool?

    enum CodingKeys: String, CodingKey {
        case message
        case attachmentIDs = "attachment_ids"
        case planRequested = "plan_requested"
        case voice
    }
}

struct AgentStreamEvent: Decodable, Sendable {
    var type: String
    var delta: String?
    var reasoning: String?
    var toolCall: ToolCallJSON?
    var toolName: String?
    var result: String?
    var error: String?
    var at: String?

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
