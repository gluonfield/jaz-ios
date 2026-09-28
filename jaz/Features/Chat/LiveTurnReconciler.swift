import Foundation

nonisolated struct LiveUserSignature: Equatable, Sendable {
    struct Attachment: Equatable, Sendable {
        var id: String
        var name: String
        var uri: String?
        var mimeType: String?
        var size: Int?
        var serverPath: String?
    }

    var sequence: Int
    var text: String
    var createdAt: String
    var attachments: [Attachment]
}

struct LiveTurnTimelineInput: Sendable {
    var messages: [ChatMessage]
    var showsSeparateUser: Bool
    var syntheticUserSignature: LiveUserSignature?
}

enum LiveTurnReconciler {
    static func reconcile(
        messages: [ChatMessage],
        liveTurn: LiveTurn?,
        grouped: Bool
    ) -> LiveTurnTimelineInput {
        guard let liveTurn else {
            return LiveTurnTimelineInput(
                messages: messages,
                showsSeparateUser: false,
                syntheticUserSignature: nil
            )
        }

        guard grouped else {
            return LiveTurnTimelineInput(
                messages: messages,
                showsSeparateUser: matchingUserIndex(in: messages, liveTurn: liveTurn) == nil,
                syntheticUserSignature: nil
            )
        }

        if let index = matchingUserIndex(in: messages, liveTurn: liveTurn) {
            var reconciled = messages
            let synthetic = syntheticUserMessage(liveTurn, sequence: messages[index].seq)
            reconciled[index] = synthetic
            return LiveTurnTimelineInput(
                messages: reconciled,
                showsSeparateUser: false,
                syntheticUserSignature: synthetic == messages[index]
                    ? nil
                    : signature(for: liveTurn, sequence: synthetic.seq)
            )
        }

        let sequence = (messages.map(\.seq).max() ?? 0) + 1
        let synthetic = syntheticUserMessage(liveTurn, sequence: sequence)
        return LiveTurnTimelineInput(
            messages: messages + [synthetic],
            showsSeparateUser: false,
            syntheticUserSignature: signature(for: liveTurn, sequence: synthetic.seq)
        )
    }

    static func matchingUserIndex(in messages: [ChatMessage], liveTurn: LiveTurn) -> Int? {
        messages.lastIndex {
            $0.seq > liveTurn.persistedThroughSequence
                && $0.role == "user"
                && $0.content.trimmed == liveTurn.user.trimmed
        }
    }

    private static func syntheticUserMessage(_ liveTurn: LiveTurn, sequence: Int) -> ChatMessage {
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
        return ChatMessage(
            seq: sequence,
            role: "user",
            content: liveTurn.user,
            reasoning: nil,
            blocks: [textBlock] + attachmentBlocks,
            createdAt: ISODate.format(liveTurn.at)
        )
    }

    private static func signature(for liveTurn: LiveTurn, sequence: Int) -> LiveUserSignature {
        LiveUserSignature(
            sequence: sequence,
            text: liveTurn.user,
            createdAt: ISODate.format(liveTurn.at),
            attachments: liveTurn.attachments.map {
                LiveUserSignature.Attachment(
                    id: $0.id,
                    name: $0.name,
                    uri: $0.uri,
                    mimeType: $0.mimeType,
                    size: $0.size,
                    serverPath: $0.serverPath
                )
            }
        )
    }
}
