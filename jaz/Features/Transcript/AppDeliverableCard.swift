// An artifact `create_artifact` delivered, in the message stream: desktop's
// `AppDeliverableCard`. A saved app opens; a draft that asks for more than a
// private app gets waits here for the person's approval.

import SwiftUI

extension EnvironmentValues {
    /// Opens a published app beside what shows its card: a chat, or the
    /// sheet the app was saved from. Nil where there is nothing to stay in,
    /// and the app then opens as its own page.
    @Entry var openPublishedApp: OpenPublishedAppAction?
}

/// Opens a published app from a thread. Two actions for one thread are equal,
/// so a chat that redraws as an answer streams leaves its rows alone.
struct OpenPublishedAppAction: Equatable {
    var sessionID: String
    var open: (String) -> Void

    func callAsFunction(_ appID: String) {
        open(appID)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID
    }
}

struct AppDeliverableCard: View {
    var deliverable: AppDeliverable
    var findHighlight: TextFindHighlight?

    @Environment(AppLibraryStore.self) private var library: AppLibraryStore?

    var body: some View {
        let shown = deliverable.approved(library?.savedDrafts ?? [:])
        switch shown {
        case .saving:
            AppCard(app: shown, findHighlight: findHighlight) {}
        case let .saved(id, _, _):
            AppCard(app: shown, findHighlight: findHighlight) {
                OpenAppButton(appID: id)
            }
        case let .pending(draft):
            PendingAppCard(draft: draft, findHighlight: findHighlight)
        }
    }
}

/// The card itself: the app's mark, its title, a line about where it stands,
/// and what the person can do with it.
private struct AppCard<Action: View>: View {
    var app: AppDeliverable
    /// What went wrong saving it, in place of where it stands.
    var error: String?
    var findHighlight: TextFindHighlight?
    @ViewBuilder var action: Action

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlightedInlineText(
                        app.title,
                        font: JazFont.ui(15, weight: .medium),
                        color: JazTheme.ink,
                        findHighlight: findHighlight
                    ))
                    .lineLimit(1)
                    Text(highlightedInlineText(
                        error ?? app.note(),
                        font: JazFont.ui(13),
                        color: error == nil ? JazTheme.ink3 : JazTheme.danger,
                        findHighlight: findHighlight
                    ))
                    .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            action
        }
        .padding(12)
        .jazPanelBackground()
        .accessibilityElement(children: .contain)
    }

    private var icon: some View {
        Group {
            switch app {
            case .saving:
                ProgressView()
                    .controlSize(.small)
                    .tint(JazTheme.ink3)
            case let .saved(_, _, kind):
                Image(systemName: kind.symbol)
            case let .pending(draft):
                Image(systemName: draft.kind.symbol)
            }
        }
        .font(.jazSystem(15, weight: .medium))
        .foregroundStyle(JazTheme.ink2)
        .frame(width: 36, height: 36)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface2)
        )
        .accessibilityHidden(true)
    }
}

private struct AppCardButton: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(JazTheme.onPrimary)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(Capsule().fill(JazTheme.primary))
                // The capsule keeps its size; the touch target is a full 44.
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .padding(.vertical, -4)
        .fixedSize()
    }
}

private struct OpenAppButton: View {
    var appID: String

    @Environment(NavigationStore.self) private var navigation: NavigationStore?
    @Environment(\.openPublishedApp) private var open

    var body: some View {
        AppCardButton(title: "Open") {
            if let open {
                open(appID)
            } else {
                navigation?.showPublishedApp(appID)
            }
        }
    }
}

/// A draft held until the person approves what it asks for. One that asks
/// for nothing saves at a tap; one that expired, or that a viewer reads, only
/// says where it stands.
private struct PendingAppCard: View {
    var draft: PendingAppDraft
    var findHighlight: TextFindHighlight?

    @Environment(AppLibraryStore.self) private var library: AppLibraryStore?

    @State private var reviewing = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        AppCard(app: .pending(draft), error: reviewing ? nil : error, findHighlight: findHighlight) {
            if draft.isExpired() || library?.canSaveApps != true {
                EmptyView()
            } else if draft.approvals.isEmpty {
                AppCardButton(title: saving ? "Saving…" : "Save artifact", action: save)
                    .disabled(saving)
            } else {
                AppCardButton(title: "Review permissions") { reviewing = true }
            }
        }
        .sheet(isPresented: $reviewing) {
            AppApprovalSheet(draft: draft, saving: saving, error: error, onApprove: save)
        }
    }

    /// Saving the draft is the approval; the card then shows the app it became.
    private func save() {
        guard let library, !saving else { return }
        saving = true
        error = nil
        Task {
            do {
                try await library.saveDraft(draft)
                reviewing = false
            } catch {
                self.error = error.localizedDescription
            }
            saving = false
        }
    }
}
