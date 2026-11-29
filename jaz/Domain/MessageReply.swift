import Foundation

nonisolated enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
}

nonisolated struct MessageReply: Codable, Hashable, Sendable {
    var type = "reply"
    var id: String
    var role: MessageRole
    var text: String

    init(id: String, role: MessageRole, text: String) {
        self.id = id
        self.role = role
        self.text = text
    }

    init?(block: MessageBlock) {
        guard block.type == "reply", let rawRole = block.role,
              let role = MessageRole(rawValue: rawRole), let text = block.text else { return nil }
        self.init(id: block.id ?? "", role: role, text: text)
    }

    init?(context: JSONValue) {
        guard case let .object(fields) = context,
              fields["type"] == .string("reply"),
              case let .string(rawRole) = fields["role"],
              case let .string(text) = fields["text"],
              let role = MessageRole(rawValue: rawRole) else { return nil }
        if case let .string(id) = fields["id"] {
            self.init(id: id, role: role, text: text)
        } else {
            self.init(id: "", role: role, text: text)
        }
    }

    var block: MessageBlock {
        MessageBlock(type: type, text: text, id: id, role: role.rawValue)
    }

    var queueContext: JSONValue {
        .object(["type": .string(type), "id": .string(id), "role": .string(role.rawValue), "text": .string(text)])
    }

    static func excerpt(_ text: String) -> String {
        let trimmed = text.trimmed
        return trimmed.count > 500 ? String(trimmed.prefix(500)).trimmed + "…" : trimmed
    }
}

extension ChatMessage {
    nonisolated var reply: MessageReply? {
        blocks.lazy.compactMap(MessageReply.init(block:)).first
    }

    nonisolated var replyAnchor: String? {
        seq > 0 ? "m\(seq)" : nil
    }
}

extension SessionEvent {
    nonisolated var replyAnchor: String? {
        if let projectionKey, !projectionKey.isEmpty { return "e\(projectionKey)" }
        return seq.map { "e\(sessionID):\($0)" }
    }
}
