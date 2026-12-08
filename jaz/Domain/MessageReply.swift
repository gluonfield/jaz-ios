import Foundation

nonisolated enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
}

nonisolated struct MessageReply: Encodable, Hashable, Sendable {
    let type = "reply"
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
        let trimmedStart = text.drop(while: \.isWhitespace)
        let prefix = trimmedStart.prefix(500)
        let excerpt = String(prefix).trimmed
        let hasMore = trimmedStart[prefix.endIndex...].contains { !$0.isWhitespace }
        return hasMore ? excerpt + "…" : excerpt
    }
}

extension ChatMessage {
    nonisolated var reply: MessageReply? {
        blocks.lazy.compactMap(MessageReply.init(block:)).first
    }

    nonisolated var messageAddress: MessageAddress {
        guard seq > 0, !isProvisional else { return MessageAddress() }
        return MessageAddress(replyAnchor: MessageAddress.savedAnchor(seq), reactionID: String(seq), reactions: reactions ?? [])
    }
}

nonisolated struct MessageAddress: Hashable, Sendable {
    var replyAnchor: String?
    var alternateAnchor: String?
    var reactionID: String?
    var reactions: [MessageReaction] = []

    static func savedAnchor(_ sequence: Int) -> String { "m\(sequence)" }

    func matches(_ anchor: String?) -> Bool {
        guard let anchor else { return false }
        return anchor == replyAnchor || anchor == alternateAnchor
    }
}

extension SessionEvent {
    nonisolated var messageAddress: MessageAddress {
        guard roomMessage != nil || type == "acp_message" else { return MessageAddress() }
        let projectionAnchor = projectionKey?.nilIfEmpty.map { "e\($0)" }
        let eventAnchor = projectionAnchor ?? durableSequence.map { "e\(sessionID):\($0)" }
        let sourceAnchor = sourceSeq.map { "e\(sessionID):\($0)" }
        let anchor = messageID ?? projectionAnchor ?? sourceAnchor ?? eventAnchor
        return MessageAddress(replyAnchor: anchor, alternateAnchor: eventAnchor, reactionID: anchor, reactions: reactions ?? [])
    }
}
