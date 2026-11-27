import Foundation

struct LiveTool: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var arguments: String?
    var result: String?
}

struct LiveTurn: Hashable, Sendable {
    enum Admission: Hashable, Sendable {
        case accepted
        case unconfirmed(String)
    }

    enum TranscriptMatch: Hashable, Sendable {
        case text
        case textAndAttachments
    }

    var sessionID: String
    var user: String
    /// Highest persisted message sequence visible when this send began. Only
    /// later messages can represent this optimistic user turn.
    var persistedThroughSequence: Int = 0
    var attachments: [LiveAttachment] = []
    var transcriptMatch: TranscriptMatch = .text
    var assistant: String = ""
    var assistantMarkdownChunks: [String] = []
    var assistantMarkdownTail: String = ""
    var reasoning: String = ""
    var tools: [LiveTool] = []
    var admission: Admission?
    var responseError: String?
    var at: Date = .now
    /// The send this turn belongs to.
    var sendID = UUID()

    var error: String? {
        if case let .unconfirmed(message) = admission { return message }
        return responseError
    }

    var isWorking: Bool { admission == nil && responseError == nil }

    func hasStoredCopy(in messages: [ChatMessage]) -> Bool {
        admission != nil && responseError == nil && storedIndex(in: messages) != nil
    }

    /// Where this turn's message is among the thread's stored messages: the
    /// latest one from the person after the send, with its text and, when
    /// the repository stores attachment blocks, its attachment IDs.
    func storedIndex(in messages: [ChatMessage]) -> Int? {
        let attachmentIDs = transcriptMatch == .textAndAttachments ? attachments.map(\.id) : nil
        return messages.lastIndex { message in
            guard message.seq > persistedThroughSequence, message.role == "user", message.content.trimmed == user.trimmed else {
                return false
            }
            guard let attachmentIDs else { return true }
            return message.blocks.filter { $0.type == "attachment" }.compactMap(\.id) == attachmentIDs
        }
    }

    mutating func settleAttachments() {
        for index in attachments.indices {
            attachments[index].uploading = false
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
