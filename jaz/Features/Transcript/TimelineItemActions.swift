import Foundation

struct TimelineItemActions {
    static let none = TimelineItemActions()

    var errorItemID: String? = nil
    var errorAction: ErrorNoticeAction? = nil

    func errorAction(for itemID: String) -> ErrorNoticeAction? {
        itemID == errorItemID ? errorAction : nil
    }
}
