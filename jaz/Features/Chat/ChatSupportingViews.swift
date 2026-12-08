import SwiftUI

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

struct ReadOnlyWorkspaceDock: View {
    var detail = "Your workspace role is Viewer. You can read conversations and preview files."

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "eye")
                .font(.jazSystem(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink2)
                .frame(width: 32, height: 32)
                .background(Circle().fill(JazTheme.surface2))

            VStack(alignment: .leading, spacing: 2) {
                Text("View-only workspace")
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(detail)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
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
        .accessibilityElement(children: .combine)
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
            Text("Implement this plan?")
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .padding(.horizontal, 8)
                .padding(.top, 2)

            Button {
                Task { await sendApproval() }
            } label: {
                let starting = pending && !clarifying
                HStack(spacing: 10) {
                    if starting {
                        LucideSpinner(size: Self.glyphSize)
                            .foregroundStyle(JazTheme.primary)
                    }
                    Text(starting ? "Starting implementation…" : "Yes, implement this plan")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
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
                        LucideGlyph(icon: .arrowUp, size: 14 * JazFont.scale)
                            .foregroundStyle(canSendClarification ? JazTheme.onPrimary : JazTheme.ink3)
                            .liveShimmer(active: pending, color: JazTheme.onPrimary)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send clarification")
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
                    withAnimation(.easeOut(duration: 0.15)) {
                        clarifying = true
                    }
                } label: {
                    HStack(spacing: 10) {
                        LucideGlyph(icon: .x, size: Self.glyphSize)
                            .foregroundStyle(JazTheme.ink3)
                        Text("No, I'll clarify first")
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

    /// Desktop's 15 px glyph beside its 14 px choice.
    private static let glyphSize = 15 * JazFont.scale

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
    var assistantSearchableText: String {
        let toolText = ToolRendering.searchableText(
            groups: ToolRendering.displayGroups(tools: tools)
        )
        return [reasoning, assistant, toolText, responseError].compactMap { $0 }
            .filter { !$0.trimmed.isEmpty }
            .joined(separator: " ")
    }
}

/// The live status line under a running thread's last turn: what it is
/// doing, on its own while the run is heard from, or a red alert once it
/// looks stuck or its provider is retrying.
struct SessionLivenessIndicator: View {
    var agent: String?
    var starting = false
    var thinking = false
    var compacting = false
    /// The provider's retry status, shown in place of the status.
    var retrying: String?
    var updatedAtDate: Date?
    var lastActivityDate: Date?

    @ScaledMetric(relativeTo: .subheadline) private var labelSize = ActivityRowMetrics.labelSize
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = ActivityRowMetrics.rowHeight

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let signal = SessionLiveness.signal(
                running: true,
                updatedAtDate: updatedAtDate,
                lastActivityDate: lastActivityDate,
                now: timeline.date
            )
            let alert = signal.isStale || retrying != nil
            let detail = SessionLiveness.detailText(for: signal, retrying: retrying != nil)
            HStack(spacing: 6) {
                if alert {
                    // Desktop's 14 px glyph beside its 14 px status.
                    LucideGlyph(icon: .circleAlert, size: labelSize * JazFont.scale)
                }
                Text(retrying ?? SessionLiveness.label(
                    agent: agent,
                    compacting: compacting,
                    stale: signal.isStale,
                    starting: starting,
                    thinking: thinking
                ))
                .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .lineLimit(1)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .font(JazFont.ui(labelSize))
            .foregroundStyle(alert ? JazTheme.danger : JazTheme.ink3)
            .liveShimmer(active: !alert)
            .frame(minHeight: rowHeight)
            .accessibilityElement(children: .combine)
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

extension View {
    /// Carries the transcript's live status line down as the reply above it
    /// grows: the line is drawn where it was and glides to where it now
    /// belongs, instead of being redrawn a line lower.
    func glidesBelowGrowingContent() -> some View {
        modifier(StatusLineGlide())
    }
}

/// A reply grows by whole lines, and nothing animates that layout change:
/// the text view above simply becomes taller. This follows the line's place
/// in the transcript and moves it there on the spring a pinned transcript
/// rises on, so at the bottom edge the two cancel and the line holds still
/// while the reply scrolls up above it.
private struct StatusLineGlide: ViewModifier {
    /// Further than this is not a reply growing: history loaded above, or a
    /// large block arriving. The line is drawn at its new place at once.
    private static let longestGlide: CGFloat = 320

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the line belongs: its top edge in the transcript's content.
    @State private var place: CGFloat?
    /// Where it is drawn, catching up with its place.
    @State private var drawn: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // The two offsets cancel once settled. A move changes the inner
            // one at once and the outer one over the glide, so the line
            // starts from where it was drawn, and a move that arrives during
            // a glide carries on from wherever the line had reached.
            .offset(y: -(place ?? drawn))
            .offset(y: drawn)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named(TranscriptScrollContent.space)).minY
            } action: { y in
                // Content only pushes the line down as it grows. Moving up
                // follows whatever shrank above it.
                let pushed = place.map { y - $0 } ?? 0
                let glides = !reduceMotion && pushed > 0.5 && pushed <= Self.longestGlide
                place = y
                withAnimation(glides ? TranscriptSettle.animation : nil) {
                    drawn = y
                }
            }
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
                        .allowsHitTesting(false)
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

/// Desktop's "Couldn't load this session" state: a title and one way forward.
/// The reason sits under it, quiet and selectable, since a phone has no
/// console to look it up in.
struct ThreadLoadFailureView: View {
    var reason: String
    var retry: () async -> Void
    @State private var retrying = false

    var body: some View {
        VStack(spacing: 8) {
            Text("Couldn't load this thread")
                .font(JazFont.ui(14, weight: .medium))
                .foregroundStyle(JazTheme.ink)
            Text(reason)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 420)
            Button {
                retrying = true
                Task {
                    await retry()
                    retrying = false
                }
            } label: {
                Text("Retry")
                    .liveShimmer(active: retrying, color: JazTheme.onPrimary)
                    .font(JazFont.ui(13, weight: .medium))
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(JazTheme.primary))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(retrying)
            .padding(.top, 8)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
