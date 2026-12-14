import Foundation

struct SentMessageDelivery: Hashable, Sendable {
    enum Target: Hashable, Sendable {
        case device(UUID)
        case groupPost(UUID)
        case outbox(String)
    }

    enum State: Hashable, Sendable {
        /// On its way to the server.
        case sending
        case failed(String)
    }

    var target: Target
    var state: State
}

extension SentMessageDelivery {
    /// The mark for a send or post standing at `delivery`: none once the
    /// server has taken it.
    init?(_ target: Target, _ delivery: LiveTurn.Delivery) {
        switch delivery {
        case .sending:
            self.init(target: target, state: .sending)
        case .accepted:
            return nil
        case let .failed(reason):
            self.init(target: target, state: .failed(reason))
        }
    }
}

/// Only the actor-matched display identity can refer to a send on this device.
struct SentMessageDeliveries: Equatable, Sendable {
    var device: [UUID: SentMessageDelivery] = [:]
    var rejected: [String: String] = [:]

    subscript(message: ChatMessage) -> SentMessageDelivery? {
        if !rejected.isEmpty, let id = message.deliveryRequestID, let reason = rejected[id] {
            return SentMessageDelivery(target: .outbox(id), state: .failed(reason))
        }
        return message.displaySendID.flatMap { device[$0] }
    }
}

struct LiveTurnTimelineInput: Sendable {
    var messages: [ChatMessage]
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
        var identities = sentIdentities
        for (sendID, index) in copies {
            identities[messages[index].seq] = sendID
        }

        var input = LiveTurnTimelineInput(messages: messages)
        if !identities.isEmpty {
            for index in messages.indices {
                guard let sendID = identities[messages[index].seq] else { continue }
                input.messages[index].displaySendID = sendID
                input.sentUsers.append(input.messages[index])
            }
        }

        // A provisional sequence orders pending rows. Cloud's durable sequence
        // comes from the event log, so it can jump past this number.
        var nextSequence = (messages.lazy.map(\.seq).max() ?? 0) + 1
        for send in sends where send.isShown && copies[send.sendID] == nil {
            let message = syntheticUserMessage(send, sequence: nextSequence)
            input.messages.append(message)
            input.sentUsers.append(message)
            input.deliveries[send.sendID] = SentMessageDelivery(.device(send.sendID), send.delivery)
            nextSequence += 1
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
}
