import SwiftUI

extension SessionStore {
    func findReplyParent(_ anchor: String, in threadID: String) async -> Bool {
        while !Task.isCancelled, let detail = details[threadID] {
            if detail.messages.contains(where: { $0.messageAddress.matches(anchor) })
                || detail.events.contains(where: { $0.messageAddress.matches(anchor) }) {
                return true
            }
            guard detail.hasEarlier, let cursor = detail.historyCursor else { return false }
            if loadingEarlierMessages.contains(threadID) {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            await loadEarlierMessages(id: threadID)
            guard details[threadID]?.historyCursor != cursor else { return false }
        }
        return false
    }
}

extension MessageInteractionState {
    func finishJump(_ request: Request) {
        highlight = request
        jump = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            if self?.highlight == request { self?.highlight = nil }
        }
    }
}
