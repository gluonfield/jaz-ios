import Foundation
import UIKit

/// Reference-counted guard for `UIApplication.shared.isIdleTimerDisabled`.
/// Dictation and live voice acquire independent leases so releasing one never
/// re-enables auto-lock while another voice activity is still running.
@MainActor
final class IdleTimerGuard {
    static let shared = IdleTimerGuard { disabled in
        UIApplication.shared.isIdleTimerDisabled = disabled
    }

    @MainActor
    final class Lease {
        private let id: UUID
        private weak var owner: IdleTimerGuard?

        fileprivate init(id: UUID, owner: IdleTimerGuard) {
            self.id = id
            self.owner = owner
        }

        func invalidate() {
            owner?.release(id)
            owner = nil
        }

        isolated deinit {
            owner?.release(id)
        }
    }

    private let setIdleTimerDisabled: @MainActor (Bool) -> Void
    private var activeLeases: Set<UUID> = []

    init(setIdleTimerDisabled: @escaping @MainActor (Bool) -> Void) {
        self.setIdleTimerDisabled = setIdleTimerDisabled
    }

    var activeCount: Int {
        activeLeases.count
    }

    var isIdleTimerDisabled: Bool {
        !activeLeases.isEmpty
    }

    func acquire() -> Lease {
        let id = UUID()
        let wasEmpty = activeLeases.isEmpty
        activeLeases.insert(id)
        if wasEmpty {
            setIdleTimerDisabled(true)
        }
        return Lease(id: id, owner: self)
    }

    private func release(_ id: UUID) {
        guard activeLeases.remove(id) != nil else { return }
        if activeLeases.isEmpty {
            setIdleTimerDisabled(false)
        }
    }
}
