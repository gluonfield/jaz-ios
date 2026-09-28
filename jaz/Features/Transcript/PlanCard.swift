// Plan card: the agent plan view, its entry rows, collapse button and
// status icon. Extracted from the former TranscriptComponents grab-bag.

import SwiftUI

private let collapsedPlanEntryLimit = 8
private let collapsedPlanExplanationLimit = 900

struct PlanCard: View {
    @Environment(StreamCoordinator.self) private var streams
    var surface: PlanSurface
    var currentSessionID: String
    var showsApprovalControls = true
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    @State private var clarification = ""
    @State private var pending = false
    @State private var error: String?
    @State private var expanded = false

    private var revealForFind: Bool {
        findHighlight?.query.trimmed.isEmpty == false
    }

    private var effectiveExpanded: Bool {
        expanded || revealForFind
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(surface.title)
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Spacer()
                if progressTotal > 0 {
                    Text("\(progressDone)/\(progressTotal)")
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .monospacedDigit()
                }
            }

            planBody

            if shouldCollapse {
                PlanCollapseButton(
                    expanded: effectiveExpanded,
                    hiddenCount: max(0, surface.entries.count - collapsedPlanEntryLimit)
                ) {
                    withAnimation(.easeOut(duration: 0.18)) {
                        expanded = !effectiveExpanded
                    }
                }
            }

            if showsApprovalControls, surface.awaitingApproval, let approvalID = surface.approvalSessionID {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button {
                            Task { await sendApproval(to: approvalID) }
                        } label: {
                            Label("Implement plan", systemImage: "checkmark")
                                .font(JazFont.ui(12, weight: .semibold))
                                .foregroundStyle(JazTheme.onPrimary)
                                .liveShimmer(active: pending, color: JazTheme.onPrimary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 40)
                                .background(Capsule().fill(JazTheme.primary))
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(pending)
                    }
                    HStack(spacing: 8) {
                        TextField("Ask for changes", text: $clarification)
                            .font(JazFont.ui(12))
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 40)
                            .background(Capsule().fill(JazTheme.bg))
                        Button("Send") {
                            Task { await sendClarification(to: approvalID) }
                        }
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.primary)
                        .frame(minWidth: 44, minHeight: 40)
                        .contentShape(Rectangle())
                        .disabled(clarification.trimmed.isEmpty || pending)
                    }
                    if let error {
                        Text(error)
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.danger)
                    }
                }
            }
        }
        .padding(12)
        .jazPanelBackground()
    }

    private var planBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let explanation = displayedExplanation {
                BoundedMarkdownText(
                        text: explanation,
                        fontSize: 13,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                .transition(.opacity)
            }

            if !displayedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(displayedEntries) { entry in
                        PlanEntryRow(
                            entry: entry,
                            strikeCompleted: surface.strikeCompleted,
                            findHighlight: findHighlight
                        )
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private var displayedExplanation: String? {
        let text = surface.explanation?.trimmed ?? ""
        guard !text.isEmpty else { return nil }
        guard shouldCollapseExplanation, !effectiveExpanded else { return text }
        return "\(String(text.prefix(collapsedPlanExplanationLimit)).trimmed)..."
    }

    private var displayedEntries: [PlanEntry] {
        guard shouldCollapseEntries, !effectiveExpanded else { return surface.entries }
        return Array(surface.entries.prefix(collapsedPlanEntryLimit))
    }

    private var shouldCollapse: Bool {
        shouldCollapseEntries || shouldCollapseExplanation
    }

    private var shouldCollapseEntries: Bool {
        surface.entries.count > collapsedPlanEntryLimit
    }

    private var shouldCollapseExplanation: Bool {
        (surface.explanation?.trimmed.count ?? 0) > collapsedPlanExplanationLimit
    }

    private var progressTotal: Int {
        surface.entries.filter { SessionEventLogic.planStepState($0) != nil }.count
    }

    private var progressDone: Int {
        surface.entries.filter { SessionEventLogic.planStepState($0) == .completed }.count
    }

    private func sendApproval(to sessionID: String) async {
        pending = true
        error = nil
        do {
            if let requestID = surface.approvalRequestID, let optionID = surface.approveOptionID {
                try await streams.answer(
                    sessionID: sessionID,
                    request: InteractiveResponseRequest(
                        requestID: requestID,
                        optionID: optionID,
                        text: nil,
                        planRequested: nil,
                        parentVisible: sessionID != currentSessionID,
                        answers: nil
                    )
                )
            } else {
                try await streams.sendFallback(
                    sessionID: sessionID,
                    text: "Implement the plan.",
                    parentVisible: sessionID != currentSessionID
                )
            }
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }

    private func sendClarification(to sessionID: String) async {
        let text = clarification.trimmed
        guard !text.isEmpty else { return }
        pending = true
        error = nil
        do {
            if let requestID = surface.approvalRequestID {
                try await streams.answer(
                    sessionID: sessionID,
                    request: InteractiveResponseRequest(
                        requestID: requestID,
                        optionID: surface.clarifyOptionID,
                        text: text,
                        planRequested: true,
                        parentVisible: sessionID != currentSessionID,
                        answers: nil
                    )
                )
            } else {
                try await streams.sendFallback(
                    sessionID: sessionID,
                    text: text,
                    planRequested: true,
                    parentVisible: sessionID != currentSessionID
                )
            }
            clarification = ""
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }
}

private struct PlanEntryRow: View {
    var entry: PlanEntry
    var strikeCompleted: Bool
    var findHighlight: TextFindHighlight?

    private var state: PlanStepState? {
        SessionEventLogic.planStepState(entry)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            PlanIcon(state: state)
                .padding(.top, 1)
            Text(renderedContent)
                .strikethrough(strikeCompleted && state == .completed)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .liveShimmer(active: state == .active, color: JazTheme.ink2)
        }
    }

    private var renderedContent: AttributedString {
        var attributed = AttributedString(entry.content)
        attributed.font = JazFont.ui(13)
        attributed.foregroundColor = JazTheme.ink2
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

private struct PlanCollapseButton: View {
    var expanded: Bool
    var hiddenCount: Int
    var action: () -> Void

    private var label: String {
        if expanded {
            return "Collapse"
        }
        if hiddenCount > 0 {
            return "Show full details (+\(hiddenCount))"
        }
        return "Show full details"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.down")
                    .font(.jazSystem(11, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                Text(label)
                    .font(JazFont.ui(12, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(JazTheme.primary)
            .padding(.horizontal, 11)
            .frame(minHeight: 40)
            .background(Capsule().fill(JazTheme.bg))
            .overlay(
                Capsule()
                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(expanded ? "Collapse details" : "Show full details")
    }
}

private struct PlanIcon: View {
    var state: PlanStepState?

    var body: some View {
        switch state {
        case .active:
            Circle()
                .fill(JazTheme.running)
                .frame(width: 6, height: 6)
                .frame(width: 16, height: 16)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.jazSystem(14))
                .foregroundStyle(JazTheme.ok)
                .frame(width: 16, height: 16)
        case .pending:
            Circle()
                .strokeBorder(JazTheme.ink3, lineWidth: 1)
                .frame(width: 12, height: 12)
                .frame(width: 16, height: 16)
        case nil:
            Circle()
                .fill(JazTheme.ink3)
                .frame(width: 4, height: 4)
                .frame(width: 16, height: 16)
        }
    }
}
