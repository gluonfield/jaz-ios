import SwiftUI

/// The one approval saving an app asks for, as desktop's `AppApprovalModal`:
/// what it wants beyond a private app's own storage.
struct AppApprovalSheet: View {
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
