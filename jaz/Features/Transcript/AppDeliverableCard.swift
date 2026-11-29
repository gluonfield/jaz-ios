// An app `publish_app` delivered, in the message stream: desktop's
// `AppDeliverableCard`. A saved app opens; a draft that asks for more than a
// private app gets waits here for the person's approval.

import SwiftUI

extension EnvironmentValues {
    /// Opens a published app beside its chat. Nil where there is no chat to
    /// stay in, and the app then opens as its own page.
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
    @Environment(NavigationStore.self) private var navigation: NavigationStore?
    @Environment(\.openPublishedApp) private var openApp
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var reviewing = false
    @State private var saving = false
    @State private var error: String?

    /// A draft the person approved is its app from then on.
    private var shown: AppDeliverable {
        if case let .pending(draft) = deliverable, let saved = library?.savedDrafts[draft.draftID] {
            return AppDeliverable(app: saved)
        }
        return deliverable
    }

    var body: some View {
        let shown = shown
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                icon(shown)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlightedInlineText(
                        shown.title,
                        font: JazFont.ui(15, weight: .medium),
                        color: JazTheme.ink,
                        findHighlight: findHighlight
                    ))
                    .lineLimit(1)
                    Text(highlightedInlineText(
                        error ?? AppDeliverableText.note(shown),
                        font: JazFont.ui(13),
                        color: error == nil ? JazTheme.ink3 : JazTheme.danger,
                        findHighlight: findHighlight
                    ))
                    .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            action(shown)
        }
        .padding(12)
        .jazPanelBackground()
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $reviewing) {
            if case let .pending(draft) = deliverable {
                AppApprovalSheet(draft: draft, saving: saving, error: error) {
                    save(draft)
                }
            }
        }
    }

    @ViewBuilder
    private func icon(_ shown: AppDeliverable) -> some View {
        Group {
            switch shown {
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

    @ViewBuilder
    private func action(_ shown: AppDeliverable) -> some View {
        switch shown {
        case .saving:
            EmptyView()
        case let .saved(id, _, _):
            actionButton("Show App") { show(id) }
        case let .pending(draft):
            if draft.isExpired() || library?.canSaveApps != true {
                EmptyView()
            } else if draft.approvals.isEmpty {
                actionButton(saving ? "Saving…" : "Save app") { save(draft) }
                    .disabled(saving)
            } else {
                actionButton("Review permissions") { reviewing = true }
            }
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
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

    private func show(_ appID: String) {
        if let openApp {
            openApp(appID)
        } else {
            navigation?.showPublishedApp(appID)
        }
    }

    private func save(_ draft: PendingAppDraft) {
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

extension AppKind {
    /// The mark an app of this kind wears on its card.
    var symbol: String {
        switch self {
        case .artifact: "macwindow"
        case .document: "doc.text"
        case .board: "square.grid.2x2"
        }
    }
}

/// The one approval saving an app asks for, as desktop's `AppApprovalModal`:
/// what it wants beyond a private app's own storage.
private struct AppApprovalSheet: View {
    let draft: PendingAppDraft
    var saving: Bool
    var error: String?
    var onApprove: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Allow “\(draft.title)”?")
                            .font(JazFont.ui(22, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Text("This app asks for more than a private app gets by default.")
                            .font(JazFont.ui(15))
                            .foregroundStyle(JazTheme.ink2)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(draft.approvals.enumerated()), id: \.offset) { index, approval in
                            if index > 0 {
                                JazTheme.borderDim.frame(height: 0.5)
                            }
                            AppApprovalRow(approval: approval)
                        }
                    }
                    .jazPanelBackground()
                    if let error {
                        ErrorNotice(message: error)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(JazTheme.bg)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button(action: onApprove) {
                    Text(saving ? "Saving…" : "Allow and save")
                        .font(JazFont.ui(16, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle(pressedScale: 0.98))
                .disabled(saving)
                .opacity(saving ? 0.6 : 1)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
            }
        }
        // Everything the app asks for is in view before it is allowed.
        .presentationDetents(draft.approvals.count > 2 ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(saving)
        .tint(JazTheme.primary)
    }
}

private struct AppApprovalRow: View {
    var approval: AppApproval

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.jazSystem(15, weight: .medium))
                .foregroundStyle(JazTheme.ink2)
                .frame(width: 24, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(JazFont.ui(15, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                Text(detail)
                    .font(JazFont.ui(14))
                    .foregroundStyle(JazTheme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if case let .tools(tools) = approval, !tools.isEmpty {
                    Text(tools.joined(separator: ", "))
                        .font(JazFont.mono(12))
                        .foregroundStyle(JazTheme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch approval {
        case .ai: "sparkles"
        case .tools: "wrench.and.screwdriver"
        case .desktop: "desktopcomputer"
        case .other: "lock.open"
        }
    }

    private var title: String {
        switch approval {
        case .ai: "Use AI"
        case .tools: "Call tools"
        case .desktop: "Use the computer it runs on"
        case let .other(capability): capability
        }
    }

    private var detail: String {
        switch approval {
        case .ai:
            "Each use is billed to whoever has the app open."
        case let .tools(tools) where tools.isEmpty:
            "It declares tool access but names no tools, so it can call none."
        case .tools:
            "It can call these tools as whoever has the app open:"
        case .desktop:
            "Only Jaz on a computer grants this. Here the app opens without it."
        case .other:
            "A permission this version of Jaz has no description for."
        }
    }
}
