import Foundation

struct LiveTool: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var arguments: String?
    var result: String?
}

struct LiveTurn: Hashable, Sendable {
    /// Where the person's message stands with the server.
    enum Delivery: Hashable, Sendable {
        /// On its way; the server has not taken it.
        case sending
        /// The server took it. It shows from here until the thread's stored
        /// messages hold its copy.
        case accepted
        /// The server never took it, and why. It stays to be sent again.
        case failed(String)
    }

    enum TranscriptMatch: Hashable, Sendable {
        case text
        case textAndAttachments
        /// Files sent without text, which Jaz Cloud stores as a note naming
        /// them.
        case attachmentNote
    }

    var sessionID: String
    var user: String
    var reply: MessageReply? = nil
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
    private(set) var delivery = Delivery.sending
    /// The send's request is over, however it ended: its reply finished, its
    /// stream dropped, or it was stopped.
    private(set) var ended = false
    /// Drawn in the chat. A prompt on its way to the queue is not at first:
    /// it shows there once it arrives.
    var isShown = true
    var responseError: String?
    var at: Date = .now
    /// The send this turn belongs to.
    var sendID = UUID()

    var error: String? {
        if case let .failed(message) = delivery { return message }
        return responseError
    }

    var isWorking: Bool { !ended && error == nil }

    /// The server took the message; its request may still be open for the
    /// reply.
    mutating func accept() {
        delivery = .accepted
    }

    /// The send's request is over. `failure` is why, for a message the
    /// server had not taken; one it had taken stays taken.
    mutating func end(failure: String? = nil) {
        ended = true
        isShown = true
        for index in attachments.indices {
            attachments[index].uploading = false
        }
        if delivery == .sending {
            delivery = failure.map(Delivery.failed) ?? .accepted
        }
    }

    /// Readies a message the server never took to be sent again, as one
    /// sent now.
    mutating func restart() {
        delivery = .sending
        ended = false
        responseError = nil
        at = .now
    }

    /// Whether `message`, stored after this send began, is its copy.
    func isCopy(_ message: ChatMessage) -> Bool {
        guard message.role == "user" else { return false }
        if let clientMessageID = message.clientMessageID {
            return UUID(uuidString: clientMessageID) == sendID
        }
        guard message.seq > persistedThroughSequence else { return false }
        if let recordedReply = message.reply, recordedReply != reply { return false }
        switch transcriptMatch {
        case .text:
            return message.content.trimmed == user.trimmed
        case .textAndAttachments:
            return message.content.trimmed == user.trimmed &&
                message.blocks.filter { $0.type == "attachment" }.compactMap(\.id) == attachments.map(\.id)
        case .attachmentNote:
            return CloudAttachmentNote.isNote(message.content)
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

extension LiveAttachment {
    /// A file as it was picked, shown from the copy on the phone.
    init(_ upload: AttachmentUpload, uploading: Bool) {
        self.init(id: upload.id, name: upload.name, mimeType: upload.mimeType, size: upload.size, uploading: uploading)
    }
}

extension Array where Element == LiveTurn {
    /// The stored message that is each send's copy, as its index in
    /// `messages`, by send. Sends take their copies in the order they were
    /// sent, one message each, so two sends of the same words never share a
    /// copy and the later one stays until its own arrives.
    func storedCopies(in messages: [ChatMessage], excluding identities: [Int: UUID] = [:]) -> [UUID: Int] {
        var copies: [UUID: Int] = [:]
        var taken: Set<Int> = []
        for send in self {
            let available = messages.indices.lazy.filter { !taken.contains($0) && identities[messages[$0].seq] == nil }
            guard let index = available.first(where: { messages[$0].clientMessageID != nil && send.isCopy(messages[$0]) })
                ?? available.first(where: { send.isCopy(messages[$0]) }) else {
                continue
            }
            taken.insert(index)
            copies[send.sendID] = index
        }
        return copies
    }
}
