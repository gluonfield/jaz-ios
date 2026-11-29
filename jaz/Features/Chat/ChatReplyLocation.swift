import Foundation

nonisolated struct ChatReplyLocation {
    var itemID: String
    var visibleCount: Int
    var turnID: String?
    var sectionLimit: Int?
}

extension ChatTimelineEntry {
    nonisolated func replyLocation(_ anchor: String, grouped: Bool, activeTurnID: String?) -> ChatReplyLocation? {
        if let item = timeline.anchored.first(where: { $0.messageAddress.matches(anchor) }) {
            return ChatReplyLocation(itemID: item.id, visibleCount: 0)
        }
        if !grouped {
            guard let index = timeline.items.firstIndex(where: { $0.messageAddress.matches(anchor) }) else { return nil }
            return ChatReplyLocation(itemID: timeline.items[index].id, visibleCount: timeline.items.count - index)
        }
        for (index, turn) in timeline.turns.enumerated() {
            let items = [turn.opener].compactMap { $0 } + turn.items
            guard let item = items.first(where: { $0.messageAddress.matches(anchor) }) else { continue }
            let sections = sections(for: turn, active: turn.id == activeTurnID)
            let sectionIndex = sections.firstIndex { section in
                switch section {
                case let .item(candidate): candidate.id == item.id
                case let .work(items, _, _): items.contains { $0.id == item.id }
                }
            }
            return ChatReplyLocation(
                itemID: item.id,
                visibleCount: timeline.turns.count - index,
                turnID: turn.id,
                sectionLimit: sectionIndex.map { sections.count - $0 }
            )
        }
        return nil
    }
}

extension TimelineItem {
    nonisolated var messageAddress: MessageAddress {
        switch self {
        case let .message(message): message.messageAddress
        case let .event(event, _) where event.type == "acp_message": event.messageAddress
        default: MessageAddress()
        }
    }
}
