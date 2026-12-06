import Foundation

nonisolated struct LiveUserSignature: Equatable, Sendable {
    struct Attachment: Equatable, Sendable {
        var id: String
        var name: String
        var uri: String?
        var mimeType: String?
        var size: Int?
        var serverPath: String?
        var uploading: Bool
    }

    var sendID: UUID
    var sequence: Int
    var text: String
    var reply: MessageReply?
    var createdAt: String
    var attachments: [Attachment]
}

/// Where a message the person sent stands, for the mark beside it. A
/// message the thread has stored carries none.
struct SentMessageDelivery: Hashable, Sendable {
    enum State: Hashable, Sendable {
        /// On its way to the server.
        case sending
        /// The server never took it, and why.
        case failed(String)
    }

    /// The send, to try it again or delete it.
    var id: UUID
    var state: State
}

extension SentMessageDelivery {
    /// The mark for a send or post standing at `delivery`: none once the
    /// server has taken it.
    init?(id: UUID, _ delivery: LiveTurn.Delivery) {
        switch delivery {
        case .sending:
            self.init(id: id, state: .sending)
        case .accepted:
            return nil
        case let .failed(reason):
            self.init(id: id, state: .failed(reason))
        }
    }
}

struct LiveTurnTimelineInput: Sendable {
    var messages: [ChatMessage]
    var syntheticUserSignatures: [LiveUserSignature] = []
    /// Rows a prepared timeline may still be missing, including sends that
    /// have settled in the store since that timeline was built.
    var sentUsers: [ChatMessage] = []
    var deliveries: [UUID: SentMessageDelivery] = [:]
}

enum LiveTurnReconciler {
    /// The thread's stored messages with every message sent from this
    /// device and not stored yet. A send's message is in the result from
    /// the tap until its stored copy stands in the same place.
    static func reconcile(
        messages: [ChatMessage],
        sends: [LiveTurn],
        sentIdentities: [Int: UUID] = [:]
    ) -> LiveTurnTimelineInput {
        guard !sends.isEmpty || !sentIdentities.isEmpty else {
            return LiveTurnTimelineInput(messages: messages)
        }
        let copies = sends.storedCopies(in: messages, excluding: sentIdentities)
        var input = LiveTurnTimelineInput(messages: messages)
        if !sentIdentities.isEmpty {
            for index in messages.indices {
                guard let sendID = sentIdentities[messages[index].seq] else { continue }
                input.messages[index].displaySendID = sendID
                input.sentUsers.append(input.messages[index])
            }
        }

        // A provisional sequence orders pending rows. Cloud's durable sequence
        // comes from the event log, so it can jump past this number.
        var nextSequence = (messages.map(\.seq).max() ?? 0) + 1
        for send in sends {
            let copy = copies[send.sendID]
            if !send.isShown {
                if let copy {
                    input.messages[copy].displaySendID = send.sendID
                    input.sentUsers.append(input.messages[copy])
                }
                continue
            }
            let synthetic: ChatMessage
            if let index = copy {
                var adopted = syntheticUserMessage(send, sequence: messages[index].seq)
                adopted.reactions = messages[index].reactions
                adopted.uploadingAttachmentIDs = []
                adopted.isProvisional = false
                synthetic = adopted
                input.messages[index] = synthetic
            } else {
                synthetic = syntheticUserMessage(send, sequence: nextSequence)
                nextSequence += 1
                input.messages.append(synthetic)
            }
            input.syntheticUserSignatures.append(signature(for: send, sequence: synthetic.seq))
            input.sentUsers.append(synthetic)
            // A message the thread has stored was delivered, whatever the
            // send itself heard back.
            if copy == nil {
                input.deliveries[send.sendID] = SentMessageDelivery(id: send.sendID, send.delivery)
            }
        }
        return input
    }

    /// The user message a live turn shows, under the given sequence.
    static func syntheticUserMessage(_ liveTurn: LiveTurn, sequence: Int) -> ChatMessage {
        let textBlock = MessageBlock(
            type: "text",
            text: liveTurn.user,
            id: "live-user-text",
            name: nil,
            uri: nil,
            mimeType: nil,
            size: nil,
            serverPath: nil,
            inputJSON: nil,
            result: nil
        )
        let attachmentBlocks = liveTurn.attachments.map { attachment in
            MessageBlock(
                type: "attachment",
                text: nil,
                id: attachment.id,
                name: attachment.name,
                uri: attachment.uri,
                mimeType: attachment.mimeType,
                size: attachment.size,
                serverPath: attachment.serverPath,
                inputJSON: nil,
                result: nil
            )
        }
        var message = ChatMessage(
            seq: sequence,
            role: "user",
            content: liveTurn.user,
            reasoning: nil,
            blocks: (liveTurn.reply.map { [$0.block] } ?? []) + [textBlock] + attachmentBlocks,
            createdAt: ISODate.format(liveTurn.at)
        )
        message.displaySendID = liveTurn.sendID
        message.uploadingAttachmentIDs = Set(liveTurn.attachments.filter(\.uploading).map(\.id))
        message.isProvisional = true
        return message
    }

    private static func signature(for liveTurn: LiveTurn, sequence: Int) -> LiveUserSignature {
        LiveUserSignature(
            sendID: liveTurn.sendID,
            sequence: sequence,
            text: liveTurn.user,
            reply: liveTurn.reply,
            createdAt: ISODate.format(liveTurn.at),
            attachments: liveTurn.attachments.map {
                LiveUserSignature.Attachment(
                    id: $0.id,
                    name: $0.name,
                    uri: $0.uri,
                    mimeType: $0.mimeType,
                    size: $0.size,
                    serverPath: $0.serverPath,
                    uploading: $0.uploading
                )
            }
        )
    }
}
