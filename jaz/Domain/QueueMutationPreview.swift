import Foundation

enum QueueMutationReceipt {
    case queue(Queue)
    /// The waiter admitted by append, if the turn did not start immediately.
    case accepted(waiting: QueuedMessage?)
}

extension QueueMutationRequest {
    enum Preview {
        case update([QueuedMessage])
        case invalid(String)
        case unchanged
    }

    func preview(in previous: [QueuedMessage]) -> Preview {
        var optimistic = previous
        switch self {
        case let .append(message):
            optimistic.append(message.waitingPrompt)
        case let .reorder(ids):
            let currentIDs = previous.compactMap(\.id)
            guard currentIDs.count == previous.count, !currentIDs.contains("") else {
                return .invalid("Queued prompt is still syncing. Try again in a moment.")
            }
            guard ids.count == currentIDs.count,
                  Set(ids).count == ids.count,
                  Set(ids) == Set(currentIDs)
            else {
                return .invalid("Queued prompts changed. Refresh and try again.")
            }
            if ids == currentIDs {
                return .unchanged
            }
            let byID = Dictionary(uniqueKeysWithValues: zip(currentIDs, previous))
            optimistic = ids.compactMap { byID[$0] }
        case let .delete(id), let .steer(id), let .edit(id, _):
            guard !id.isEmpty else {
                return .invalid("Queued prompt is still syncing. Try again in a moment.")
            }
            guard let index = previous.firstIndex(where: { $0.id == id }) else {
                return .invalid("Queued prompts changed. Refresh and try again.")
            }
            if case let .edit(_, text) = self {
                optimistic[index].text = text
            } else {
                optimistic.remove(at: index)
            }
        }
        return .update(optimistic)
    }
}

extension SubmitTurn {
    var waitingPrompt: QueuedMessage {
        QueuedMessage(
            text: text,
            attachmentIDs: attachmentIDs,
            planRequested: planRequested,
            contexts: contexts,
            goalRequested: goalRequested,
            clientRequestID: clientRequestID
        )
    }
}
