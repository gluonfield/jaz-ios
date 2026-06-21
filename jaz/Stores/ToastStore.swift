import Foundation
import Observation
import SwiftUI

struct AppToast: Identifiable, Hashable {
    enum Style: Hashable {
        case info
        case success
        case danger
    }

    var id = UUID()
    var message: String
    var context: String?
    var style: Style
    var createdAt = Date()
}

@MainActor
@Observable
final class ToastStore {
    private(set) var toasts: [AppToast] = []
    private var shownKeys: Set<String> = []

    func show(
        _ message: String,
        style: AppToast.Style = .info,
        context: String? = nil,
        dedupeKey: String? = nil
    ) {
        let text = message.trimmed
        guard !text.isEmpty else { return }
        if let dedupeKey, !dedupeKey.isEmpty {
            guard !shownKeys.contains(dedupeKey) else { return }
            shownKeys.insert(dedupeKey)
        }

        let toast = AppToast(
            message: text,
            context: context?.trimmed.isEmpty == false ? context?.trimmed : nil,
            style: style
        )
        withAnimation(.easeOut(duration: 0.18)) {
            toasts.append(toast)
            if toasts.count > 3 {
                toasts.removeFirst(toasts.count - 3)
            }
        }

        let id = toast.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            self?.dismiss(id)
        }
    }

    func dismiss(_ id: AppToast.ID) {
        withAnimation(.easeIn(duration: 0.14)) {
            toasts.removeAll { $0.id == id }
        }
    }

    func clear() {
        withAnimation(.easeIn(duration: 0.14)) {
            toasts.removeAll()
        }
        shownKeys.removeAll()
    }
}
