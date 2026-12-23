import Foundation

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
    }

    var sessionID: String
    var user: String
    var actorUserID: String? = nil
    var reply: MessageReply? = nil
    /// Highest persisted message sequence visible when this send began. Only
    /// later messages can represent this optimistic user turn.
    var persistedThroughSequence: Int = 0
    /// The next send already in history, while this row still awaits its copy.
    var beforeSequence: Int?
    var attachments: [LiveAttachment] = []
    var transcriptMatch: TranscriptMatch = .text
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
        beforeSequence = nil
        at = .now
    }

    func matches(_ prompt: QueuedMessage) -> Bool {
        sameTurnActor(actorUserID, prompt.actorUserID) && prompt.clientRequestID.flatMap(UUID.init(uuidString:)) == sendID
    }

    /// Whether `message`, stored after this send began, is its copy.
    func isCopy(_ message: ChatMessage) -> Bool {
        guard message.role == "user", sameTurnActor(actorUserID, message.actorUserID) else { return false }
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
        }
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
    init(_ attachment: Attachment, replacing original: LiveAttachment? = nil) {
        self.init(
            id: attachment.id,
            name: attachment.name,
            uri: attachment.uri,
            mimeType: attachment.mimeType ?? original?.mimeType,
            size: attachment.size ?? original?.size,
            serverPath: attachment.serverPath,
            uploading: false
        )
    }

    /// A file as it was picked, shown from the copy on the phone.
    init(_ upload: AttachmentUpload, uploading: Bool) {
        self.init(id: upload.id, name: upload.name, mimeType: upload.mimeType, size: upload.size, uploading: uploading)
    }
}

/// A partial history can include a later send before an earlier one. Keep
/// the stored rows in server order and insert each missing row immediately
/// before the next known copy, or at the end if none has arrived yet.
struct SentMessageMatches {
    private(set) var copies: [UUID: ChatMessage] = [:]
    private(set) var before: [UUID: Int] = [:]
    private(set) var pending: [Int?: [LiveTurn]] = [:]

    init(_ sends: [LiveTurn], in messages: [ChatMessage], excluding identities: [Int: UUID]) {
        guard !sends.isEmpty else { return }
        var taken: Set<Int> = []
        for send in sends {
            let available = messages.indices.lazy.filter { !taken.contains($0) && identities[messages[$0].seq] == nil }
            guard let index = available.first(where: { messages[$0].clientMessageID != nil && send.isCopy(messages[$0]) })
                ?? available.first(where: { send.isCopy(messages[$0]) }) else { continue }
            taken.insert(index)
            copies[send.sendID] = messages[index]
        }
        var next: Int?
        for send in sends.reversed() where send.isShown {
            if let copy = copies[send.sendID] {
                next = copy.seq
            } else {
                if let saved = send.beforeSequence, messages.contains(where: { $0.seq == saved }) {
                    next = min(next ?? saved, saved)
                }
                before[send.sendID] = next
            }
        }
        for send in sends where send.isShown && copies[send.sendID] == nil {
            pending[before[send.sendID], default: []].append(send)
        }
    }
}
