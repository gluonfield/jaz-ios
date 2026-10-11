import SwiftUI

private func liveAttachmentSizeLabel(_ size: Int) -> String {
    if size < 1_024 { return "\(size) B" }
    if size < 1_024 * 1_024 { return "\(size / 1_024) KB" }
    return String(format: "%.1f MB", Double(size) / Double(1_024 * 1_024))
}

struct ArchivedThreadDock: View {
    var error: String?
    var restoring: Bool
    var onRestore: () -> Void
    var onDismissError: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "archivebox")
                    .font(.jazSystem(14, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(JazTheme.primarySoft))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Archived thread")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                    Text("Restore it to continue the conversation.")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(2)
                }

                Spacer(minLength: 10)

                Button(action: onRestore) {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.jazSystem(12, weight: .semibold))
                        Text(restoring ? "Restoring" : "Restore")
                            .liveShimmer(active: restoring, color: JazTheme.onPrimary)
                    }
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(restoring ? JazTheme.primary.opacity(0.72) : JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(restoring)
                .accessibilityLabel(restoring ? "Restoring archived thread" : "Restore archived thread")
            }

            if let error, !error.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.jazSystem(12, weight: .semibold))
                        .foregroundStyle(JazTheme.danger)
                    Text(error)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button(action: onDismissError) {
                        Image(systemName: "xmark")
                            .font(.jazSystem(10, weight: .bold))
                            .foregroundStyle(JazTheme.ink3)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss restore error")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .fill(JazTheme.dangerSoft)
                )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusPanel, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusPanel, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }
}

struct PlanDecisionDockCard: View {
    @Environment(StreamCoordinator.self) private var streams

    var surface: PlanSurface
    var currentSessionID: String

    @State private var clarifying = false
    @State private var clarification = ""
    @State private var pending = false
    @State private var error: String?
    @FocusState private var clarificationFocused: Bool

    private var approvalSessionID: String? {
        let id = surface.approvalSessionID?.trimmed ?? ""
        return id.isEmpty ? nil : id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.clipboard")
                    .font(.jazSystem(13, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(JazTheme.primarySoft))

                VStack(alignment: .leading, spacing: 1) {
                    Text("Implement this plan?")
                        .font(JazFont.ui(14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                    Text(planSummary)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }

            Button {
                Task { await sendApproval() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.jazSystem(12, weight: .bold))
                        .foregroundStyle(JazTheme.primary)
                    Text(pending && !clarifying ? "Starting implementation..." : "Yes, implement this plan")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .liveShimmer(active: pending && !clarifying, color: JazTheme.ink)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(Capsule().fill(JazTheme.bg))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(pending || approvalSessionID == nil)

            if clarifying {
                HStack(spacing: 8) {
                    TextField("What should change in this plan?", text: $clarification)
                        .font(JazFont.ui(13))
                        .textFieldStyle(.plain)
                        .focused($clarificationFocused)
                        .submitLabel(.send)
                        .onSubmit {
                            Task { await sendClarification() }
                        }

                    Button {
                        Task { await sendClarification() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.jazSystem(12, weight: .bold))
                            .foregroundStyle(canSendClarification ? JazTheme.onPrimary : JazTheme.ink3)
                            .liveShimmer(active: pending, color: JazTheme.onPrimary)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .background(Circle().fill(canSendClarification ? JazTheme.primary : JazTheme.surface3))
                    .disabled(!canSendClarification || pending)
                }
                .padding(.leading, 13)
                .padding(.trailing, 3)
                .frame(minHeight: 40)
                .background(Capsule().fill(JazTheme.bg))
                .onAppear {
                    clarificationFocused = true
                }
            } else {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        clarifying = true
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "text.bubble")
                            .font(.jazSystem(12, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                        Text("Ask for changes")
                            .font(JazFont.ui(13, weight: .semibold))
                            .foregroundStyle(JazTheme.ink2)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(pending)
            }

            if let error {
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .jazPanelBackground(cornerRadius: JazTheme.radiusCard)
    }

    private var planSummary: String {
        let count = surface.entries.count
        if count == 0 { return "Plan waiting for approval" }
        if count == 1 { return "1 step waiting for approval" }
        return "\(count) steps waiting for approval"
    }

    private var canSendClarification: Bool {
        !clarification.trimmed.isEmpty && approvalSessionID != nil
    }

    private func sendApproval() async {
        guard let approvalSessionID else { return }
        pending = true
        error = nil
        do {
            if let requestID = surface.approvalRequestID, let optionID = surface.approveOptionID {
                try await streams.answer(
                    sessionID: approvalSessionID,
                    request: InteractiveResponseRequest(
                        requestID: requestID,
                        optionID: optionID,
                        text: nil,
                        planRequested: nil,
                        parentVisible: approvalSessionID != currentSessionID,
                        answers: nil
                    )
                )
            } else {
                try await streams.sendFallback(
                    sessionID: approvalSessionID,
                    text: "Implement the plan.",
                    parentVisible: approvalSessionID != currentSessionID
                )
            }
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }

    private func sendClarification() async {
        guard let approvalSessionID, canSendClarification else { return }
        let text = clarification.trimmed
        pending = true
        error = nil
        do {
            if let requestID = surface.approvalRequestID {
                try await streams.answer(
                    sessionID: approvalSessionID,
                    request: InteractiveResponseRequest(
                        requestID: requestID,
                        optionID: surface.clarifyOptionID,
                        text: text,
                        planRequested: true,
                        parentVisible: approvalSessionID != currentSessionID,
                        answers: nil
                    )
                )
            } else {
                try await streams.sendFallback(
                    sessionID: approvalSessionID,
                    text: text,
                    planRequested: true,
                    parentVisible: approvalSessionID != currentSessionID
                )
            }
            clarification = ""
            clarifying = false
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }
}

extension LiveTurn {
    var userSearchableText: String {
        let attachmentText = attachments.map { attachment in
            let detail = attachment.uploading ? "Uploading" : attachment.size.map(liveAttachmentSizeLabel) ?? ""
            return [
                attachment.name,
                detail
            ]
                .map(\.trimmed)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        return ([user] + attachmentText)
            .filter { !$0.trimmed.isEmpty }
            .joined(separator: " ")
    }

    var assistantSearchableText: String {
        let toolText = ToolRendering.searchableText(
            groups: ToolRendering.displayGroups(tools: tools)
        )
        return [reasoning, assistant, toolText, error].compactMap { $0 }
            .filter { !$0.trimmed.isEmpty }
            .joined(separator: " ")
    }

}

struct SessionLivenessIndicator: View {
    /// The thread's agent, named while it starts or looks stuck.
    var agent: String?
    var running: Bool
    var starting = false
    var thinking = false
    var activeOperation: String?
    var updatedAtDate: Date?
    var lastActivityDate: Date?

    @ScaledMetric(relativeTo: .subheadline) private var labelSize = ActivityRowMetrics.labelSize

    private var agentName: String {
        displayAgentName(agent)
    }

    private func label(stale: Bool) -> String {
        if activeOperation == "compact" {
            return stale ? "Compaction is still marked running" : "Compacting"
        }
        if stale {
            return "\(agentName) is still marked running"
        }
        if starting {
            return "Starting \(agentName)"
        }
        return thinking ? "Thinking" : "Working"
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let signal = SessionLiveness.signal(
                running: running,
                updatedAtDate: updatedAtDate,
                lastActivityDate: lastActivityDate,
                now: timeline.date
            )
            if signal.isVisible {
                let detail = SessionLiveness.detailText(for: signal)
                HStack(spacing: 6) {
                    if signal.isStale {
                        Image(systemName: "exclamationmark.circle")
                            .font(.jazSystem(14, weight: .medium))
                    }
                    Text(label(stale: signal.isStale))
                        .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }
                .font(JazFont.ui(labelSize))
                .foregroundStyle(signal.isStale ? JazTheme.danger : JazTheme.ink3)
                .liveShimmer(active: !signal.isStale)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The transcript's one live line ("Thinking", "Working").
struct TranscriptStatusLabel: View {
    var text: String

    @ScaledMetric(relativeTo: .subheadline) private var labelSize = ActivityRowMetrics.labelSize
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = ActivityRowMetrics.rowHeight

    var body: some View {
        Text(text)
            .font(JazFont.ui(labelSize))
            .foregroundStyle(JazTheme.ink3)
            .lineLimit(1)
            .liveShimmer()
            .frame(minHeight: rowHeight, alignment: .leading)
            .accessibilityLabel(text)
    }
}

struct SessionLivenessTail: View {
    var agent: String?
    var starting = false
    var thinking = false
    var activeOperation: String?
    var updatedAtDate: Date?
    var lastActivityDate: Date?

    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = ActivityRowMetrics.rowHeight

    var body: some View {
        HStack {
            SessionLivenessIndicator(
                agent: agent,
                running: true,
                starting: starting,
                thinking: thinking,
                activeOperation: activeOperation,
                updatedAtDate: updatedAtDate,
                lastActivityDate: lastActivityDate
            )
            Spacer(minLength: 0)
        }
        .frame(minHeight: rowHeight)
        .frame(maxWidth: 720, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private func displayAgentName(_ value: String?) -> String {
    let slug = (value ?? "").trimmed
    if slug.isEmpty { return "Agent" }
    switch slug.lowercased().replacingOccurrences(of: "-", with: "_") {
    case "codex":
        return "Codex"
    case "claude":
        return "Claude"
    case "grok":
        return "Grok"
    default:
        return slug
            .split { $0 == "_" || $0 == "-" || $0 == " " }
            .map { part in
                part.prefix(1).uppercased() + part.dropFirst()
            }
            .joined(separator: " ")
    }
}

struct MessageFocusHighlight: ViewModifier {
    var active: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .strokeBorder(JazTheme.primary.opacity(0.55), lineWidth: 1.25)
                        .padding(-7)
                }
            }
            .background {
                if active {
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .fill(JazTheme.primarySoft.opacity(0.52))
                        .padding(-7)
                        .shadow(color: JazTheme.primary.opacity(0.14), radius: 10, y: 4)
                }
            }
            .animation(.easeOut(duration: 0.18), value: active)
    }
}

struct EarlierHistoryButton: View {
    var hiddenCount: Int
    var unit: String
    var action: () -> Void

    var body: some View {
        if hiddenCount > 0 {
            HStack {
                Spacer()
                Button(action: action) {
                    Label("Earlier history", systemImage: "chevron.up")
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.bg))
                        .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityHint("\(hiddenCount) earlier \(unit)")
                Spacer()
            }
        }
    }
}

struct EmptyThreadView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left")
                .font(.jazSystem(24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text("No messages yet")
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text("Use the composer below to start this thread.")
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }
}

struct TimelinePreparingView: View {
    var body: some View {
        Text("Opening thread")
            .font(JazFont.ui(12))
            .foregroundStyle(JazTheme.ink3)
            .liveShimmer()
            .padding(12)
            .accessibilityLabel("Opening thread")
            .accessibilityHidden(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

func chatElapsedMilliseconds(since start: Date) -> Int {
    max(0, Int(Date().timeIntervalSince(start) * 1_000))
}

// MARK: - Token usage

struct TokenUsageSheet: View {
    let usage: Usage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let usage, UsageSummary.hasData(usage) {
                        let summary = UsageSummary(usage: usage)
                        let total = summary.total
                        statRow("Uncached input", value: summary.uncachedInput)
                        statRow("Output", value: usage.outputTokens ?? 0)
                        if total > 0 {
                            statRow("Total", value: total)
                        }
                        statRow("Cache read", value: usage.cachedInputTokens ?? 0)
                        if let write = usage.cachedWriteTokens, write > 0 {
                            statRow("Cache write", value: write)
                        }
                        if let reasoning = usage.reasoningOutputTokens, reasoning > 0 {
                            statRow("Reasoning", value: reasoning)
                        }
                        if let context = usage.contextTokens, context > 0 {
                            let window = usage.contextWindowTokens
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Latest context")
                                        .font(JazFont.ui(13))
                                        .foregroundStyle(JazTheme.ink2)
                                    Spacer()
                                    if let window {
                                        Text("\(formatTokens(context)) / \(formatTokens(window))")
                                            .font(JazFont.mono(12))
                                            .foregroundStyle(JazTheme.ink)
                                    } else {
                                        Text(formatTokens(context))
                                            .font(JazFont.mono(12))
                                            .foregroundStyle(JazTheme.ink)
                                    }
                                }
                                if let contextPercent = summary.contextPercent {
                                    let pct = min(100, max(0, Int(round(contextPercent * 100))))
                                    HStack(spacing: 8) {
                                        GeometryReader { proxy in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(JazTheme.surface2)
                                                Capsule()
                                                    .fill(JazTheme.primary)
                                                    .frame(width: proxy.size.width * Double(pct) / 100)
                                            }
                                        }
                                        .frame(height: 4)
                                        Text("\(pct)%")
                                            .font(JazFont.mono(11))
                                            .foregroundStyle(JazTheme.ink3)
                                            .monospacedDigit()
                                    }
                                }
                            }
                        }
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "chart.bar")
                                .font(.jazSystem(22))
                                .foregroundStyle(JazTheme.ink3)
                            Text("No usage yet")
                                .font(JazFont.ui(14, weight: .semibold))
                                .foregroundStyle(JazTheme.ink)
                            Text("Send a message to record token usage for this thread.")
                                .font(JazFont.ui(12))
                                .foregroundStyle(JazTheme.ink3)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    }
                }
                .padding(20)
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Token usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .medium))
                }
            }
        }
    }

    private func statRow(_ label: String, value: Int) -> some View {
        HStack {
            Text(label)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink2)
            Spacer()
            Text(formatTokens(value))
                .font(JazFont.mono(12))
                .foregroundStyle(JazTheme.ink)
        }
    }

}
