import Foundation

struct LiveTool: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var arguments: String?
    var result: String?
}

struct LiveTurn: Hashable, Sendable {
    var sessionID: String
    var user: String
    /// Highest persisted message sequence visible when this send began. Only
    /// later messages can represent this optimistic user turn.
    var persistedThroughSequence: Int = 0
    var attachments: [LiveAttachment] = []
    var assistant: String = ""
    var assistantMarkdownChunks: [String] = []
    var assistantMarkdownTail: String = ""
    var reasoning: String = ""
    var tools: [LiveTool] = []
    var error: String?
    var at: Date = .now
    /// The send this turn belongs to.
    var sendID = UUID()

    /// Where this turn's message is among the thread's stored messages: the
    /// latest one from the person after the send, with its text.
    func storedIndex(in messages: [ChatMessage]) -> Int? {
        messages.lastIndex {
            $0.seq > persistedThroughSequence
                && $0.role == "user"
                && $0.content.trimmed == user.trimmed
        }
    }

    mutating func appendAssistant(_ delta: String) {
        guard !delta.isEmpty else { return }
        assistant += delta
        let split = MarkdownStreamingBuffer.append(delta, to: assistantMarkdownTail)
        assistantMarkdownChunks.append(contentsOf: split.chunks)
        assistantMarkdownTail = split.tail
    }

    mutating func appendReasoning(_ delta: String) {
        guard !delta.isEmpty else { return }
        reasoning += delta
    }
}

struct LiveAttachment: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var uri: String?
    var mimeType: String?
    var size: Int?
    var serverPath: String?
    var uploading: Bool
}
