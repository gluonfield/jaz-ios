import SwiftUI

private let initialVisibleTurns = 14
private let visibleTurnBatch = 24
private let initialVisibleItems = 90
private let visibleItemBatch = 120
private let nearBottomThreshold: CGFloat = 80
private let minimumTranscriptBottomPadding: CGFloat = 160
private let transcriptDockGap: CGFloat = 16
private let bottomAnchorID = "bottom"
private let liveUserFindID = "live-turn:user"
private let liveAssistantFindID = "live-turn:assistant"

private func liveAttachmentSizeLabel(_ size: Int) -> String {
    if size < 1_024 { return "\(size) B" }
    if size < 1_024 * 1_024 { return "\(size / 1_024) KB" }
    return String(format: "%.1f MB", Double(size) / Double(1_024 * 1_024))
}

private struct FindMatch: Hashable, Sendable {
    var id: String
    var occurrence: Int
}

private enum FindMatcher {
    static func cacheKey(for query: String) -> String {
        query
            .trimmed
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    static func matches(id: String, text: String, needle: String) -> [FindMatch] {
        let count = occurrenceCount(in: text, needle: needle)
        guard count > 0 else { return [] }
        return (0..<count).map { FindMatch(id: id, occurrence: $0) }
    }

    static func occurrenceCount(in haystack: String, needle: String) -> Int {
        let needle = needle.trimmed
        guard !needle.isEmpty, !haystack.isEmpty else { return 0 }

        var count = 0
        var cursor = haystack.startIndex
        while cursor < haystack.endIndex,
              let range = haystack.range(
                of: needle,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: cursor..<haystack.endIndex
              ) {
            count += 1
            cursor = range.upperBound
        }
        return count
    }
}

struct ChatView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var sessionID: String

    @State private var loading = true
    @State private var visibleHistoryCount = initialVisibleItems
    @State private var findOpen = false
    @State private var findQuery = ""
    @State private var activeFindIndex = 0
    @State private var queueError: String?
    @State private var archivedActionError: String?
    @State private var restoringArchived = false
    @State private var showContext = false
    @State private var showTokenUsage = false
    @State private var contextFileReference: FileReference?
    @State private var contextPreviewURL: URL?
    @State private var transcriptNearBottom = true
    @State private var showScrollToBottom = false
    @State private var voiceMode = false
    @State private var composerDockHeight: CGFloat = 0
    @State private var timelineCache = ChatTimelineCache()
    @State private var pendingMessageFocus: PendingMessageFocus?
    @State private var highlightedMessageSeq: Int?
    @State private var highlightedMessageToken: UUID?
    @FocusState private var findFocused: Bool

    private var detail: ThreadDetail? {
        sessionStore.details[sessionID]
    }

    private var session: JazSession? {
        detail?.session ??
            sessionStore.sessions.first { $0.id == sessionID } ??
            sessionStore.archivedSessions.first { $0.id == sessionID }
    }

    private var isArchived: Bool {
        session?.archived == true
    }

    private var liveTurn: LiveTurn? {
        streams.liveTurn(for: sessionID)
    }

    private var livenessLastActivityAt: String? {
        var candidates: [(String, Date)] = []
        if let liveTurn {
            candidates.append((ISO8601DateFormatter().string(from: liveTurn.at), liveTurn.at))
        }
        detail?.events.forEach { event in
            if let date = ISODate.parse(event.at) {
                candidates.append((event.at, date))
            }
        }
        streams.events(for: sessionID).forEach { event in
            if let date = ISODate.parse(event.at) {
                candidates.append((event.at, date))
            }
        }
        detail?.activity.forEach { entry in
            if let date = ISODate.parse(entry.at) {
                candidates.append((entry.at, date))
            }
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }

    private var running: Bool {
        streams.isStreaming(sessionID: sessionID) ||
            streams.isCancelling(sessionID: sessionID) ||
            session?.status == "running" ||
            acpStateRunning
    }

    private var cancelling: Bool {
        streams.isCancelling(sessionID: sessionID)
    }

    private var acpStateRunning: Bool {
        guard groupTurns else { return false }
        let state = detail?.acpState?.trimmed.lowercased() ?? ""
        return state == "running" || state == "starting"
    }

    private var groupTurns: Bool {
        let runtime = session?.runtime.lowercased()
        let runtimeType = session?.runtimeRef?.type.lowercased()
        return runtime == "acp" || runtimeType == "acp"
    }

    var body: some View {
        bodyContent
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle(threadDisplayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { threadToolbar }
            .safeAreaBar(edge: .top, spacing: 0) {
                if findOpen {
                    VStack(spacing: 0) {
                        findBar
                        Divider().overlay(JazTheme.borderDim)
                    }
                }
            }
        .onChange(of: sessionID) { _, _ in
            visibleHistoryCount = groupTurns ? initialVisibleTurns : initialVisibleItems
            timelineCache.reset()
            queueError = nil
            archivedActionError = nil
            restoringArchived = false
            showContext = false
            contextFileReference = nil
            contextPreviewURL = nil
            transcriptNearBottom = true
            showScrollToBottom = false
            voiceMode = false
            pendingMessageFocus = nil
            highlightedMessageSeq = nil
            highlightedMessageToken = nil
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            composerDock
        }
        .onPreferenceChange(ComposerDockHeightPreferenceKey.self) { height in
            let next = ceil(height)
            if abs(next - composerDockHeight) > 0.5 {
                composerDockHeight = next
            }
        }
        .sheet(isPresented: $showContext) {
            ThreadContextView(
                sessionID: sessionID,
                initialFileReference: contextFileReference,
                initialPreviewURL: contextPreviewURL
            )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showTokenUsage) {
            TokenUsageSheet(usage: session?.usage)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $voiceMode) {
            VoiceModeView(sessionID: sessionID) {
                voiceMode = false
            }
        }
        .task(id: sessionID) {
            streams.subscribeEvents(for: sessionID)
            loading = true
            await sessionStore.loadThread(id: sessionID)
            loading = false
            notifyLoadedSessionErrors()
            consumePendingMessageFocus()
            if let pending = navigation.takePendingMessage(for: sessionID) {
                streams.sendMessage(
                    sessionID: sessionID,
                    text: pending.text,
                    planRequested: pending.planRequested,
                    attachments: pending.attachments
                )
            } else if navigation.takePendingVoice(for: sessionID), voiceAvailable {
                voiceMode = true
            }
        }
        .onChange(of: loadedSessionErrorSignature) { _, _ in
            notifyLoadedSessionErrors()
        }
        .onChange(of: navigation.messageFocusRequests[sessionID]?.token) { _, _ in
            consumePendingMessageFocus()
        }
        .onDisappear {
            streams.disconnectEvents(for: sessionID)
        }
    }

    private var queuedPrompts: [QueuedMessage] {
        sessionStore.queuedMessages(for: sessionID)
    }

    private var steerDisabled: Bool {
        running && session?.runtime.lowercased() != "acp"
    }

    private var planAvailable: Bool {
        guard let detail else { return true }
        let runtime = detail.session.runtime.lowercased()
        let runtimeType = detail.session.runtimeRef?.type.lowercased()
        guard runtime == "acp" || runtimeType == "acp" else { return true }
        let modes = detail.acpModes
        let modesKnown = modes?.planModeID?.trimmed.isEmpty == false ||
            modes?.currentModeID?.trimmed.isEmpty == false ||
            modes?.executionModeID?.trimmed.isEmpty == false ||
            modes?.availableModes?.isEmpty == false
        guard modesKnown else { return true }
        return modes?.planModeID?.trimmed.isEmpty == false
    }

    private var voiceAvailable: Bool {
        guard let session else { return false }
        let runtime = session.runtime.lowercased()
        let runtimeType = session.runtimeRef?.type.lowercased()
        return runtime != "acp" && runtimeType != "acp"
    }

    private var loadedSessionErrorSignature: String {
        guard let detail else { return "" }
        var parts = detail.events.compactMap { event -> String? in
            guard let message = event.acp?.error?.trimmed, !message.isEmpty else { return nil }
            return "\(event.acp?.id ?? event.sessionID):\(message)"
        }
        if let snapshot = detail.ownACPSnapshot,
           let message = snapshot.error?.trimmed,
           !message.isEmpty {
            parts.append("\(snapshot.id):\(message)")
        }
        parts += detail.acpChildren.compactMap { snapshot -> String? in
            guard let message = snapshot.error?.trimmed, !message.isEmpty else { return nil }
            return "\(snapshot.id):\(message)"
        }
        return parts.joined(separator: "|")
    }

    private var composerDock: some View {
        let decision = currentPlanDecision

        return VStack(spacing: 8) {
            if isArchived {
                ArchivedThreadDock(
                    error: archivedActionError,
                    restoring: restoringArchived,
                    onRestore: restoreArchivedThread,
                    onDismissError: { archivedActionError = nil }
                )
                .padding(.horizontal, 12)
            } else if let decision {
                PlanDecisionDockCard(
                    surface: decision.surface,
                    currentSessionID: sessionID
                )
                .padding(.horizontal, 12)
            } else {
                if let queueError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(JazTheme.danger)
                        Text(queueError)
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.ink2)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            self.queueError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(JazTheme.ink3)
                                .frame(width: 40, height: 40)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss queue error")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                            .fill(JazTheme.dangerSoft)
                    )
                    .padding(.horizontal, 12)
                }

                QueuedPromptListView(
                    prompts: queuedPrompts,
                    steerDisabled: steerDisabled,
                    onSteer: { index in
                        Task { await applyQueueMutation { await sessionStore.steerQueuedPrompt(sessionID: sessionID, index: index) } }
                    },
                    onDelete: { index in
                        Task { await applyQueueMutation { await sessionStore.deleteQueuedPrompt(sessionID: sessionID, index: index) } }
                    },
                    onEdit: { index, text in
                        Task { await applyQueueMutation { await sessionStore.editQueuedPrompt(sessionID: sessionID, index: index, text: text) } }
                    },
                    onMove: { from, to in
                        Task { await applyQueueMutation { await sessionStore.moveQueuedPrompt(sessionID: sessionID, from: from, to: to) } }
                    }
                )
                .padding(.horizontal, 12)

                ChatComposer(
                    sessionID: sessionID,
                    fileRoot: fileMentionRoot,
                    running: running,
                    stopping: cancelling,
                    planAvailable: planAvailable,
                    onSend: sendComposerMessage,
                    onVoice: voiceAvailable ? { voiceMode = true } : nil,
                    onCancel: {
                        Task { await streams.cancel(sessionID: sessionID) }
                    }
                )
            }
        }
        .padding(.top, dockTopPadding(decision: decision))
        .padding(.bottom, 4)
        .background(
            LinearGradient(
                colors: [JazTheme.bg.opacity(0), JazTheme.bg.opacity(0.85), JazTheme.bg],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ComposerDockHeightPreferenceKey.self,
                    value: proxy.size.height
                )
            }
        )
    }

    private func dockTopPadding(decision: TimelinePlanDecision?) -> CGFloat {
        if isArchived || !queuedPrompts.isEmpty || queueError != nil || decision != nil {
            return 10
        }
        return 0
    }

    private var currentPlanDecision: TimelinePlanDecision? {
        guard !isArchived else { return nil }
        guard let detail else { return nil }
        let entry = cachedTimelineEntry(
            messages: timelineMessages(for: detail),
            detail: detail,
            liveEvents: streams.events(for: sessionID)
        )
        guard let decision = entry.timeline.latestPlanDecision,
              decision.surface.awaitingApproval,
              decision.surface.approvalSessionID?.trimmed.isEmpty == false,
              entry.timeline.pendingPermissionIDs.isEmpty,
              liveTurn == nil,
              !streams.isStreaming(sessionID: sessionID),
              planDecisionIsCurrent(decision, detail: detail)
        else { return nil }
        return decision
    }

    private func planDecisionIsCurrent(_ decision: TimelinePlanDecision, detail: ThreadDetail) -> Bool {
        let planAt = ISODate.parse(decision.at)?.timeIntervalSince1970 ?? 0
        let latestUserAt = detail.messages
            .filter { $0.role == "user" }
            .compactMap { ISODate.parse($0.createdAt)?.timeIntervalSince1970 }
            .max() ?? 0
        return planAt >= latestUserAt
    }

    private func sendComposerMessage(_ text: String, _ planRequested: Bool, _ attachments: [AttachmentUpload]) {
        guard !isArchived else {
            archivedActionError = "Restore this thread before sending a message."
            return
        }
        if running {
            Task {
                await applyQueueMutation {
                    await sessionStore.queuePrompt(
                        sessionID: sessionID,
                        text: text,
                        planRequested: planRequested,
                        attachments: attachments
                    )
                }
            }
        } else {
            queueError = nil
            streams.sendMessage(
                sessionID: sessionID,
                text: text,
                planRequested: planRequested,
                attachments: attachments
            )
        }
    }

    private func restoreArchivedThread() {
        guard !restoringArchived else { return }
        restoringArchived = true
        archivedActionError = nil
        Task { @MainActor in
            let error = await sessionStore.unarchive(sessionID: sessionID)
            restoringArchived = false
            if let error {
                archivedActionError = error
            } else {
                toastStore.show("Restored thread", style: .success)
            }
        }
    }

    private func sendArtifactPrompt(_ text: String) {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty else { return }
        sendComposerMessage(trimmed, false, [])
    }

    private var fileMentionRoot: String? {
        if let cwd = session?.runtimeRef?.cwd?.trimmed, !cwd.isEmpty {
            return cwd
        }
        if let projectPath = session?.runtimeRef?.projectPath?.trimmed, !projectPath.isEmpty {
            return projectPath
        }
        return nil
    }

    private func applyQueueMutation(_ operation: () async -> String?) async {
        if let error = await operation() {
            queueError = error
        } else {
            queueError = nil
        }
    }

    private var threadDisplayTitle: String {
        let trimmed = session?.title?.trimmed ?? ""
        return trimmed.isEmpty ? "Thread" : trimmed
    }

    @ToolbarContentBuilder
    private var threadToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                navigation.showNewChat()
            } label: {
                Image(systemName: "plus")
            }
            .keyboardShortcut("n", modifiers: .command)
            .accessibilityLabel("Start new chat")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    toggleFind()
                } label: {
                    Label(findOpen ? "Close find" : "Find", systemImage: "magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: .command)

                Button {
                    contextFileReference = nil
                    showContext = true
                } label: {
                    Label("Thread Context", systemImage: "sidebar.right")
                }

                Button {
                    showTokenUsage = true
                } label: {
                    Label("Token usage", systemImage: "chart.bar")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More thread actions")
        }
    }

    private var findBar: some View {
        let matches = currentFindMatches
        let hasQuery = !findQuery.trimmed.isEmpty
        let activeMatch = matches.isEmpty ? 0 : normalizedFindIndex(matchCount: matches.count) + 1

        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            TextField("Find in thread", text: $findQuery)
                .font(JazFont.ui(14))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($findFocused)
                .submitLabel(.search)
                .onSubmit {
                    activeFindIndex += 1
                }
            Spacer(minLength: 8)
            Text(hasQuery ? "\(activeMatch)/\(matches.count)" : "")
                .font(JazFont.mono(11))
                .foregroundStyle(JazTheme.ink3)
                .monospacedDigit()
                .frame(minWidth: 42, alignment: .trailing)
            Button {
                activeFindIndex -= 1
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .foregroundStyle(JazTheme.ink2)
            .disabled(matches.isEmpty)
            .keyboardShortcut(.upArrow, modifiers: .command)
            Button {
                activeFindIndex += 1
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .foregroundStyle(JazTheme.ink2)
            .disabled(matches.isEmpty)
            .keyboardShortcut(.downArrow, modifiers: .command)
            Button {
                closeFind()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .foregroundStyle(JazTheme.ink2)
            .accessibilityLabel("Close thread search")
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(JazTheme.surface)
        .onAppear {
            DispatchQueue.main.async {
                findFocused = true
            }
        }
        .onChange(of: findQuery) { _, _ in
            activeFindIndex = 0
        }
    }

    private func toggleFind() {
        if findOpen {
            closeFind()
        } else {
            openFind()
        }
    }

    private func openFind() {
        withAnimation(.easeOut(duration: 0.16)) {
            findOpen = true
        }
        DispatchQueue.main.async {
            findFocused = true
        }
    }

    private func closeFind() {
        withAnimation(.easeOut(duration: 0.16)) {
            findOpen = false
        }
        findQuery = ""
        activeFindIndex = 0
        findFocused = false
        showScrollToBottom = !transcriptNearBottom
    }

    private var currentFindMatches: [FindMatch] {
        let query = findQuery.trimmed
        guard findOpen, !query.isEmpty, let detail else { return [] }
        let renderSeparateLive = shouldRenderSeparateLiveTurn
        let entry = cachedTimelineEntry(
            messages: timelineMessages(for: detail),
            detail: detail,
            liveEvents: streams.events(for: sessionID)
        )
        return cachedFindMatches(in: entry, query: query) +
            (renderSeparateLive ? liveFindMatches(liveTurn: liveTurn, query: query) : [])
    }

    @ViewBuilder
    private var bodyContent: some View {
        if loading && detail == nil {
            ScrollView {
                SkeletonRows(count: 8)
                    .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = sessionStore.detailErrors[sessionID], detail == nil {
            VStack(spacing: 12) {
                ErrorNotice(message: error)
                    .frame(maxWidth: 520)
                Button("Retry") {
                    Task { await sessionStore.loadThread(id: sessionID, force: true) }
                }
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(JazTheme.primary)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let detail {
            transcript(detail)
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func transcript(_ detail: ThreadDetail) -> some View {
        let liveEvents = streams.events(for: sessionID)
        let grouped = groupTurns
        let renderSeparateLiveTurn = shouldRenderSeparateLiveTurn
        let entry = cachedTimelineEntry(
            messages: timelineMessages(for: detail),
            detail: detail,
            liveEvents: liveEvents
        )
        let timeline = entry.timeline
        let trimmedFindQuery = findQuery.trimmed
        let findActive = findOpen && !trimmedFindQuery.isEmpty
        let historyCount = grouped ? timeline.turns.count : timeline.items.count
        let baselineVisibleHistory = grouped ? initialVisibleTurns : initialVisibleItems
        let historyBatchSize = grouped ? visibleTurnBatch : visibleItemBatch
        let focusedMessageSeq = pendingMessageFocus?.seq ?? highlightedMessageSeq
        let focusVisibleCount = focusedMessageSeq
            .flatMap { visibleHistoryCountToIncludeMessage(seq: $0, timeline: timeline, grouped: grouped) } ?? 0
        let effectiveVisibleCount = min(
            historyCount,
            max(visibleHistoryCount, baselineVisibleHistory, focusVisibleCount)
        )
        let historyStart = findActive ? 0 : max(0, historyCount - effectiveVisibleCount)
        let hiddenHistoryCount = historyStart
        let visibleItems = Array(timeline.items.dropFirst(historyStart))
        let visibleTurns = Array(timeline.turns.dropFirst(historyStart))
        let findMatches = cachedFindMatches(in: entry, query: trimmedFindQuery) +
            (renderSeparateLiveTurn ? liveFindMatches(liveTurn: liveTurn, query: trimmedFindQuery) : [])
        let findMatchIDs = Set(findMatches.map(\.id))
        let activeFindMatch = normalizedMatch(findMatches)
        let activeMatchID = activeFindMatch?.id
        let bottomPadding = transcriptBottomPadding
        let timelineEmpty = timeline.items.isEmpty && timeline.anchored.isEmpty && (liveTurn == nil || !renderSeparateLiveTurn)
        let liveSize = (liveTurn?.assistant.count ?? 0) +
            (liveTurn?.reasoning.count ?? 0) +
            ((liveTurn?.tools.count ?? 0) * 17)
        let liveUserVersion = [liveTurn?.user, liveTurn?.attachments.map { "\($0.id):\($0.uri ?? ""):\($0.uploading)" }.joined(separator: ",")]
            .compactMap { $0 }
            .joined(separator: "|")
        let liveEventVersion = liveEvents.map { "\($0.id):\($0.at)" }.joined(separator: "|")
        let contentVersion = "\(detail.messages.count):\(detail.events.count):\(liveEventVersion):\(liveUserVersion):\(liveSize):\(queuedPrompts.count):\(running):\(Int(bottomPadding.rounded()))"

        return ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if timelineEmpty && !running {
                            EmptyThreadView()
                        }

                        EarlierHistoryButton(
                            hiddenCount: hiddenHistoryCount,
                            unit: grouped ? "turns" : "history items"
                        ) {
                            let anchorID = firstVisibleHistoryAnchorID(
                                grouped: grouped,
                                visibleTurns: visibleTurns,
                                visibleItems: visibleItems
                            )
                            visibleHistoryCount = min(historyCount, effectiveVisibleCount + historyBatchSize)
                            if let anchorID {
                                DispatchQueue.main.async {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        proxy.scrollTo(anchorID, anchor: .top)
                                    }
                                }
                            }
                        }

                        if grouped {
                            ForEach(Array(visibleTurns.enumerated()), id: \.element.id) { offset, turn in
                                let turnIndex = historyStart + offset
                                turnView(
                                    turn,
                                    timeline: timeline,
                                    active: running && turnIndex == timeline.turns.count - 1,
                                    findActive: findActive,
                                    findMatches: findMatchIDs,
                                    activeFindMatch: activeFindMatch
                                )
                            }
                        } else {
                            ForEach(visibleItems) { item in
                                timelineView(
                                    item,
                                    timeline: timeline,
                                    active: running && item.id == timeline.items.last?.id,
                                    findState: findState(for: item.id, matches: findMatchIDs, activeID: activeMatchID),
                                    activeFindMatch: activeFindMatch
                                )
                                    .id(item.id)
                            }
                        }

                        if let liveTurn, renderSeparateLiveTurn {
                            LiveTurnView(
                                live: liveTurn,
                                userFindID: liveUserFindID,
                                assistantFindID: liveAssistantFindID,
                                userFindHighlight: textFindHighlight(
                                    for: findState(for: liveUserFindID, matches: findMatchIDs, activeID: activeMatchID),
                                    itemID: liveUserFindID,
                                    activeMatch: activeFindMatch
                                ),
                                assistantFindHighlight: textFindHighlight(
                                    for: findState(for: liveAssistantFindID, matches: findMatchIDs, activeID: activeMatchID),
                                    itemID: liveAssistantFindID,
                                    activeMatch: activeFindMatch
                                ),
                                onOpenFileReference: openFileReference,
                                onOpenWebURL: openPreviewURL,
                                onArtifactPrompt: sendArtifactPrompt
                            )
                        } else if grouped && running, let session {
                            SessionLivenessTail(
                                session: session,
                                lastActivityAt: livenessLastActivityAt
                            )
                        }

                        if !timeline.anchored.isEmpty {
                            ForEach(timeline.anchored) { item in
                                timelineView(
                                    item,
                                    timeline: timeline,
                                    findState: findState(for: item.id, matches: findMatchIDs, activeID: activeMatchID),
                                    activeFindMatch: activeFindMatch
                                )
                                    .id(item.id)
                            }
                        }

                        if let error = detail.session.error, detail.session.status == "error" {
                            ErrorNotice(message: error, context: sessionErrorContext(detail.session))
                        }

                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchorID)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, bottomPadding)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.visibleRect.maxY >= max(0, geometry.contentSize.height - nearBottomThreshold)
                } action: { _, isNearBottom in
                    transcriptNearBottom = isNearBottom
                    showScrollToBottom = !isNearBottom && !findActive
                }

                if showScrollToBottom && !findActive {
                    Button {
                        scrollToBottom(proxy, animated: true)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(JazTheme.ink)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(JazTheme.surface))
                            .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    }
                    .buttonStyle(PressableButtonStyle())
                    // Anchor the arrow to the top edge of the composer pill:
                    // safeAreaBar(.bottom) already pushes our content above
                    // the dock, so a tiny breathing-room padding is all that
                    // separates the arrow from the composer's top edge.
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    .accessibilityLabel("Jump to latest message")
                }
            }
            .refreshable {
                await sessionStore.loadThread(id: sessionID, force: true)
            }
            .onAppear {
                visibleHistoryCount = effectiveVisibleCount
                if !focusPendingMessageIfPossible(proxy: proxy, timeline: timeline, grouped: grouped) {
                    scrollToBottom(proxy, animated: false)
                }
            }
            .onChange(of: grouped) { _, isGrouped in
                visibleHistoryCount = isGrouped ? initialVisibleTurns : initialVisibleItems
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: historyCount) { oldCount, nextCount in
                if nextCount > oldCount && !transcriptNearBottom && !findActive {
                    visibleHistoryCount = min(nextCount, visibleHistoryCount + (nextCount - oldCount))
                } else {
                    visibleHistoryCount = min(nextCount, max(visibleHistoryCount, baselineVisibleHistory))
                }
                focusPendingMessageIfPossible(proxy: proxy, timeline: timeline, grouped: grouped)
            }
            .onChange(of: activeFindIndex) { _, _ in
                guard let id = activeMatchID else { return }
                showScrollToBottom = false
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: activeMatchID) { _, id in
                guard let id else { return }
                showScrollToBottom = false
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: pendingMessageFocus?.token) { _, _ in
                focusPendingMessageIfPossible(proxy: proxy, timeline: timeline, grouped: grouped)
            }
            .onChange(of: contentVersion) { _, _ in
                guard !findActive else { return }
                if focusPendingMessageIfPossible(proxy: proxy, timeline: timeline, grouped: grouped) {
                    return
                }
                if transcriptNearBottom {
                    scrollToBottom(proxy, animated: true)
                } else {
                    showScrollToBottom = true
                }
            }
        }
    }

    private var shouldRenderSeparateLiveTurn: Bool {
        liveTurn != nil && !groupTurns
    }

    private func timelineMessages(for detail: ThreadDetail) -> [ChatMessage] {
        guard groupTurns,
              let liveTurn,
              detail.messages.last(where: { $0.role == "user" })?.content.trimmed != liveTurn.user.trimmed
        else { return detail.messages }
        return detail.messages + [liveTurn.syntheticUserMessage(after: detail.messages.last?.seq)]
    }

    private func cachedTimelineEntry(
        messages: [ChatMessage],
        detail: ThreadDetail,
        liveEvents: [SessionEvent]
    ) -> ChatTimelineEntry {
        timelineCache.entry(messages: messages, detail: detail, liveEvents: liveEvents, sessionID: sessionID)
    }

    private func firstVisibleHistoryAnchorID(
        grouped: Bool,
        visibleTurns: [TimelineTurn],
        visibleItems: [TimelineItem]
    ) -> String? {
        if grouped {
            guard let turn = visibleTurns.first else { return nil }
            return turn.opener?.id ?? turn.items.first?.id
        }
        return visibleItems.first?.id
    }

    private var transcriptBottomPadding: CGFloat {
        max(minimumTranscriptBottomPadding, composerDockHeight + transcriptDockGap)
    }

    private func cachedFindMatches(in entry: ChatTimelineEntry, query: String) -> [FindMatch] {
        timelineCache.findMatches(entry: entry, query: query, groupTurns: groupTurns)
    }

    private func liveFindMatches(liveTurn: LiveTurn?, query: String) -> [FindMatch] {
        let needle = query.trimmed
        guard !needle.isEmpty, let liveTurn else { return [] }
        return FindMatcher.matches(id: liveUserFindID, text: liveTurn.userSearchableText, needle: needle) +
            FindMatcher.matches(id: liveAssistantFindID, text: liveTurn.assistantSearchableText, needle: needle)
    }

    private func normalizedMatch(_ matches: [FindMatch]) -> FindMatch? {
        guard !matches.isEmpty else { return nil }
        return matches[normalizedFindIndex(matchCount: matches.count)]
    }

    private func normalizedFindIndex(matchCount: Int) -> Int {
        guard matchCount > 0 else { return 0 }
        return ((activeFindIndex % matchCount) + matchCount) % matchCount
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        // Don't pre-empt `showScrollToBottom` — the geometry observer flips
        // it once the scroll actually lands at the bottom. If we set it to
        // false here and the scroll fails for some reason, the user just
        // sees the button vanish without anything happening, which was
        // the bug we were hitting.
        transcriptNearBottom = true
        let action = {
            proxy.scrollTo(bottomAnchorID, anchor: .bottom)
        }
        if animated {
            withAnimation(.easeOut(duration: 0.22), action)
        } else {
            DispatchQueue.main.async(execute: action)
        }
        // Re-snap on the next runloop in case the content grew during the
        // scroll (streaming tokens, composer dock height changes, keyboard
        // appearance) and the first scrollTo undershot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
            }
        }
    }

    private func consumePendingMessageFocus() {
        guard let request = navigation.takePendingMessageFocus(for: sessionID) else { return }
        pendingMessageFocus = request
        highlightedMessageSeq = request.seq
        highlightedMessageToken = request.token
    }

    @discardableResult
    private func focusPendingMessageIfPossible(
        proxy: ScrollViewProxy,
        timeline: TimelineBuild,
        grouped: Bool
    ) -> Bool {
        guard let request = pendingMessageFocus,
              let targetID = messageItemID(seq: request.seq, timeline: timeline)
        else { return false }

        if let requiredVisibleCount = visibleHistoryCountToIncludeMessage(
            seq: request.seq,
            timeline: timeline,
            grouped: grouped
        ) {
            visibleHistoryCount = max(visibleHistoryCount, requiredVisibleCount)
        }

        let token = request.token
        pendingMessageFocus = nil
        highlightedMessageSeq = request.seq
        highlightedMessageToken = token
        transcriptNearBottom = false
        showScrollToBottom = true

        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard highlightedMessageToken == token else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                highlightedMessageSeq = nil
                highlightedMessageToken = nil
            }
        }

        return true
    }

    private func messageItemID(seq: Int, timeline: TimelineBuild) -> String? {
        for item in timeline.items + timeline.anchored {
            if case let .message(message) = item, message.seq == seq {
                return item.id
            }
        }
        return nil
    }

    private func visibleHistoryCountToIncludeMessage(
        seq: Int,
        timeline: TimelineBuild,
        grouped: Bool
    ) -> Int? {
        if grouped {
            guard let index = timeline.turns.firstIndex(where: { turn in
                turnContainsMessageSeq(turn, seq: seq)
            }) else { return nil }
            return timeline.turns.count - index
        }

        guard let index = timeline.items.firstIndex(where: { item in
            itemIsMessageSeq(item, seq: seq)
        }) else { return nil }
        return timeline.items.count - index
    }

    private func turnContainsMessageSeq(_ turn: TimelineTurn, seq: Int) -> Bool {
        if let opener = turn.opener, itemIsMessageSeq(opener, seq: seq) {
            return true
        }
        return turn.items.contains { itemIsMessageSeq($0, seq: seq) }
    }

    private func itemIsMessageSeq(_ item: TimelineItem, seq: Int) -> Bool {
        if case let .message(message) = item {
            return message.seq == seq
        }
        return false
    }

    @ViewBuilder
    private func timelineView(
        _ item: TimelineItem,
        timeline: TimelineBuild,
        active: Bool = false,
        findState: FindMatchState = .none,
        activeFindMatch: FindMatch? = nil
    ) -> some View {
        switch item {
        case let .message(message):
            MessageBubble(
                message: message,
                sessionID: sessionID,
                findHighlight: textFindHighlight(for: findState, itemID: item.id, activeMatch: activeFindMatch),
                onOpenFileReference: openFileReference,
                onOpenWebURL: openPreviewURL,
                onArtifactPrompt: sendArtifactPrompt
            )
            .modifier(FindMatchHighlight(state: findState))
            .modifier(MessageFocusHighlight(active: highlightedMessageSeq == message.seq))
        case .event, .tools:
            EventRow(
                item: item,
                timeline: timeline,
                currentSessionID: sessionID,
                active: active,
                findHighlight: textFindHighlight(for: findState, itemID: item.id, activeMatch: activeFindMatch),
                onOpenSession: { navigation.selectSession($0) },
                onOpenFileReference: openFileReference,
                onOpenWebURL: openPreviewURL,
                onArtifactPrompt: sendArtifactPrompt
            )
            .modifier(FindMatchHighlight(state: findState))
        }
    }

    @ViewBuilder
    private func turnView(
        _ turn: TimelineTurn,
        timeline: TimelineBuild,
        active: Bool,
        findActive: Bool,
        findMatches: Set<String>,
        activeFindMatch: FindMatch?
    ) -> some View {
        let activeMatchID = activeFindMatch?.id
        let sections = turnSections(for: turn, timeline: timeline, active: active, findActive: findActive)
        VStack(alignment: .leading, spacing: 18) {
            ForEach(sections) { section in
                switch section {
                case let .item(item):
                    timelineView(
                        item,
                        timeline: timeline,
                        active: active,
                        findState: findState(for: item.id, matches: findMatches, activeID: activeMatchID),
                        activeFindMatch: activeFindMatch
                    )
                        .id(item.id)
                case let .work(items, duration, _):
                    WorkSectionView(
                        items: items,
                        duration: duration,
                        timeline: timeline,
                        currentSessionID: sessionID,
                        active: active,
                        forceOpen: findActive,
                        findQuery: self.findQuery.trimmed,
                        findMatches: findMatches,
                        activeFindMatch: activeFindMatch,
                        onOpenSession: { navigation.selectSession($0) },
                        onOpenFileReference: openFileReference,
                        onOpenWebURL: openPreviewURL,
                        onArtifactPrompt: sendArtifactPrompt
                    )
                }
            }
        }
    }

    private func findState(for id: String, matches: Set<String>, activeID: String?) -> FindMatchState {
        guard matches.contains(id) else { return .none }
        return id == activeID ? .active : .passive
    }

    private func textFindHighlight(
        for state: FindMatchState,
        itemID: String? = nil,
        activeMatch: FindMatch? = nil
    ) -> TextFindHighlight? {
        let query = findQuery.trimmed
        guard state != .none, findOpen, !query.isEmpty else { return nil }
        let activeOccurrence = state == .active && activeMatch?.id == itemID ? activeMatch?.occurrence : nil
        return TextFindHighlight(query: query, active: state == .active, activeOccurrence: activeOccurrence)
    }

    private func openFileReference(_ reference: FileReference) {
        contextFileReference = reference
        contextPreviewURL = nil
        showContext = true
    }

    private func openPreviewURL(_ url: URL) {
        if let deepLink = JazDeepLink.parse(url) {
            navigation.open(deepLink)
            return
        }
        contextPreviewURL = url
        contextFileReference = nil
        showContext = true
    }

    private func sessionErrorContext(_ session: JazSession) -> String? {
        let parts = [session.modelProvider, session.model]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
        let context = parts.joined(separator: " / ")
        return context.isEmpty ? nil : context
    }

    private func notifyLoadedSessionErrors() {
        guard let detail else { return }
        for event in detail.events {
            guard let message = event.acp?.error?.trimmed, !message.isEmpty else { continue }
            let subject = event.acp?.id.trimmed.isEmpty == false ? event.acp?.id.trimmed ?? sessionID : sessionID
            toastStore.show(
                message,
                style: .danger,
                context: acpErrorContext(event.acp),
                dedupeKey: "critical:\(sessionID):\(subject):\(message)"
            )
        }
        if let snapshot = detail.ownACPSnapshot {
            notifySnapshotError(snapshot)
        }
        for snapshot in detail.acpChildren {
            notifySnapshotError(snapshot)
        }
    }

    private func notifySnapshotError(_ snapshot: ACPJobSnapshot) {
        guard let message = snapshot.error?.trimmed, !message.isEmpty else { return }
        toastStore.show(
            message,
            style: .danger,
            context: snapshotErrorContext(snapshot),
            dedupeKey: "critical:\(sessionID):\(snapshot.id):\(message)"
        )
    }

    private func acpErrorContext(_ acp: ACPEvent?) -> String? {
        for value in [acp?.title, acp?.agent] {
            if let text = value?.trimmed, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private func snapshotErrorContext(_ snapshot: ACPJobSnapshot) -> String? {
        for value in [snapshot.title, snapshot.acpAgent] {
            if let text = value?.trimmed, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private func turnSections(for turn: TimelineTurn, timeline: TimelineBuild, active: Bool, findActive: Bool) -> [TurnSection] {
        var sections: [TurnSection] = []
        if let opener = turn.opener {
            sections.append(.item(opener))
        }

        var work: [TimelineItem] = []
        let lastContentIndex = turn.items.lastIndex { item in
            if case let .event(event, _) = item {
                return event.content?.trimmed.isEmpty == false
            }
            return false
        } ?? -1

        func flushWork() {
            guard !work.isEmpty else { return }
            let batch = work
            work = []
            let start = turn.opener?.timeInterval ?? batch.first?.timeInterval ?? 0
            let end = batch.last?.timeInterval ?? start
            let key = "work:\(turn.index):\(sections.count):\(batch.first?.id ?? "")"
            sections.append(.work(batch, duration: max(0, end - start), key: key))
        }

        for (index, item) in turn.items.enumerated() {
            let collapsible = !active &&
                index < lastContentIndex &&
                TimelineBuilder.isCollapsibleWork(item, timeline: timeline)
            if collapsible {
                work.append(item)
            } else {
                flushWork()
                sections.append(.item(item))
            }
        }
        flushWork()
        return sections
    }
}

private struct ArchivedHeaderBadge: View {
    var body: some View {
        Label {
            Text("archived")
                .lineLimit(1)
        } icon: {
            Image(systemName: "archivebox")
                .font(.system(size: 9, weight: .semibold))
        }
        .font(JazFont.mono(10, weight: .medium))
        .foregroundStyle(JazTheme.ink2)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(Capsule().fill(JazTheme.surface2))
        .accessibilityLabel("Archived thread")
    }
}

private struct ArchivedThreadDock: View {
    var error: String?
    var restoring: Bool
    var onRestore: () -> Void
    var onDismissError: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "archivebox")
                    .font(.system(size: 14, weight: .semibold))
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
                        if restoring {
                            ProgressView()
                                .controlSize(.small)
                                .tint(JazTheme.onPrimary)
                        } else {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text(restoring ? "Restoring" : "Restore")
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
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(JazTheme.danger)
                    Text(error)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button(action: onDismissError) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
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

private struct PlanDecisionDockCard: View {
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
                    .font(.system(size: 13, weight: .semibold))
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
                    if pending && !clarifying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.primary)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(JazTheme.primary)
                    }
                    Text(pending && !clarifying ? "Starting implementation..." : "Yes, implement this plan")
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
                        if pending {
                            ProgressView()
                                .controlSize(.small)
                                .tint(JazTheme.onPrimary)
                                .frame(width: 40, height: 40)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(canSendClarification ? JazTheme.onPrimary : JazTheme.ink3)
                                .frame(width: 40, height: 40)
                        }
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
                            .font(.system(size: 12, weight: .semibold))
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
            try await streams.sendFallback(
                sessionID: approvalSessionID,
                text: "Implement the plan.",
                parentVisible: approvalSessionID != currentSessionID
            )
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
            try await streams.sendFallback(
                sessionID: approvalSessionID,
                text: text,
                planRequested: true,
                parentVisible: approvalSessionID != currentSessionID
            )
            clarification = ""
            clarifying = false
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }
}

private struct ChatTimelineEntry {
    var signature: ChatTimelineSignature
    var timeline: TimelineBuild
}

private final class ChatTimelineCache {
    private var cachedEntry: ChatTimelineEntry?
    private var cachedFindSignature: ChatTimelineSignature?
    private var cachedFindGrouped = false
    private var cachedFindQuery = ""
    private var cachedFindMatches: [FindMatch] = []

    func reset() {
        cachedEntry = nil
        resetFindCache()
    }

    func entry(messages: [ChatMessage], detail: ThreadDetail, liveEvents: [SessionEvent], sessionID: String) -> ChatTimelineEntry {
        let signature = ChatTimelineSignature(messages: messages, detail: detail, liveEvents: liveEvents, sessionID: sessionID)
        if let cachedEntry, cachedEntry.signature == signature {
            return cachedEntry
        }
        let timeline = TimelineBuilder.build(
            messages: messages,
            events: detail.events,
            ownSnapshot: detail.ownACPSnapshot,
            childSnapshots: detail.acpChildren,
            liveEvents: liveEvents,
            sessionID: sessionID
        )
        let entry = ChatTimelineEntry(signature: signature, timeline: timeline)
        cachedEntry = entry
        resetFindCache()
        return entry
    }

    func findMatches(entry: ChatTimelineEntry, query: String, groupTurns: Bool) -> [FindMatch] {
        let needle = query.trimmed
        let cacheKey = FindMatcher.cacheKey(for: needle)
        guard !needle.isEmpty else { return [] }
        if cachedFindSignature == entry.signature,
           cachedFindGrouped == groupTurns,
           cachedFindQuery == cacheKey {
            return cachedFindMatches
        }

        let matches = Self.findMatches(timeline: entry.timeline, needle: needle, groupTurns: groupTurns)
        cachedFindSignature = entry.signature
        cachedFindGrouped = groupTurns
        cachedFindQuery = cacheKey
        cachedFindMatches = matches
        return matches
    }

    private func resetFindCache() {
        cachedFindSignature = nil
        cachedFindGrouped = false
        cachedFindQuery = ""
        cachedFindMatches = []
    }

    private static func findMatches(timeline: TimelineBuild, needle: String, groupTurns: Bool) -> [FindMatch] {
        let anchoredMatches = timeline.anchored.flatMap { item in
            FindMatcher.matches(id: item.id, text: item.searchableText, needle: needle)
        }
        if groupTurns {
            let turnMatches = timeline.turns.flatMap { turn -> [FindMatch] in
                var matches: [FindMatch] = []
                if let opener = turn.opener {
                    matches += FindMatcher.matches(id: opener.id, text: opener.searchableText, needle: needle)
                }
                matches += turn.items.flatMap { item in
                    FindMatcher.matches(id: item.id, text: item.searchableText, needle: needle)
                }
                return matches
            }
            return turnMatches + anchoredMatches
        }
        let itemMatches = timeline.items.flatMap { item in
            FindMatcher.matches(id: item.id, text: item.searchableText, needle: needle)
        }
        return itemMatches + anchoredMatches
    }
}

private extension LiveTurn {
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
        let toolText = tools
            .filter { !ToolRendering.isHiddenToolName($0.name) }
            .map { tool in
                ToolRendering.visibleToolSearchableText(
                    name: tool.name,
                    arguments: tool.arguments,
                    result: tool.result,
                    pending: tool.result == nil
                )
        }
        return ([reasoning, assistant].compactMap { $0 } + toolText + [error].compactMap { $0 })
            .filter { !$0.trimmed.isEmpty }
            .joined(separator: " ")
    }

    func syntheticUserMessage(after lastSequence: Int?) -> ChatMessage {
        let textBlock = MessageBlock(
            type: "text",
            text: user,
            id: "live-user-text",
            name: nil,
            uri: nil,
            mimeType: nil,
            size: nil,
            serverPath: nil,
            inputJSON: nil,
            result: nil
        )
        let attachmentBlocks = attachments.map { attachment in
            MessageBlock(
                type: "attachment",
                text: nil,
                id: attachment.id,
                name: attachment.name,
                uri: attachment.uri,
                mimeType: attachment.mimeType,
                size: attachment.size,
                serverPath: attachment.serverPath,
                inputJSON: nil,
                result: nil
            )
        }
        return ChatMessage(
            seq: (lastSequence ?? 0) + 1_000_000,
            role: "user",
            content: user,
            reasoning: nil,
            blocks: [textBlock] + attachmentBlocks,
            createdAt: ISO8601DateFormatter().string(from: at)
        )
    }
}

private struct ChatTimelineSignature: Equatable {
    var sessionID: String
    var sessionStatus: String
    var sessionUpdatedAt: String
    var messages: Int
    var events: Int
    var ownSnapshot: Int
    var children: Int
    var liveEvents: Int

    init(messages: [ChatMessage], detail: ThreadDetail, liveEvents: [SessionEvent], sessionID: String) {
        self.sessionID = sessionID
        sessionStatus = detail.session.status
        sessionUpdatedAt = detail.session.updatedAt
        self.messages = Self.messagesFingerprint(messages)
        events = Self.eventsFingerprint(detail.events)
        ownSnapshot = Self.snapshotFingerprint(detail.ownACPSnapshot)
        children = Self.childrenFingerprint(detail.acpChildren)
        self.liveEvents = Self.eventsFingerprint(liveEvents)
    }

    private static func messagesFingerprint(_ messages: [ChatMessage]) -> Int {
        var hasher = Hasher()
        hasher.combine(messages.count)
        for message in messages {
            hasher.combine(message.seq)
            hasher.combine(message.role)
            hasher.combine(message.createdAt)
            hasher.combine(message.content.count)
            hasher.combine(message.reasoning?.count ?? 0)
            hasher.combine(message.blocks.count)
            for block in message.blocks {
                hasher.combine(block.type)
                hasher.combine(block.stableID)
                hasher.combine(block.text?.count ?? 0)
                hasher.combine(block.name)
                hasher.combine(block.uri)
                hasher.combine(block.mimeType)
                hasher.combine(block.size ?? 0)
                hasher.combine(block.serverPath)
                hasher.combine(block.inputJSON?.count ?? 0)
                hasher.combine(block.result?.count ?? 0)
            }
        }
        return hasher.finalize()
    }

    private static func eventsFingerprint(_ events: [SessionEvent]) -> Int {
        var hasher = Hasher()
        hasher.combine(events.count)
        for event in events {
            eventFingerprint(event, into: &hasher)
        }
        return hasher.finalize()
    }

    private static func childrenFingerprint(_ children: [ACPJobSnapshot]) -> Int {
        var hasher = Hasher()
        hasher.combine(children.count)
        for child in children {
            snapshotFingerprint(child, into: &hasher)
        }
        return hasher.finalize()
    }

    private static func snapshotFingerprint(_ snapshot: ACPJobSnapshot?) -> Int {
        var hasher = Hasher()
        if let snapshot {
            snapshotFingerprint(snapshot, into: &hasher)
        } else {
            hasher.combine("nil")
        }
        return hasher.finalize()
    }

    private static func snapshotFingerprint(_ snapshot: ACPJobSnapshot, into hasher: inout Hasher) {
        hasher.combine(snapshot.id)
        hasher.combine(snapshot.slug)
        hasher.combine(snapshot.title)
        hasher.combine(snapshot.parentID)
        hasher.combine(snapshot.acpAgent)
        hasher.combine(snapshot.acpSession)
        hasher.combine(snapshot.state)
        hasher.combine(snapshot.stopReason)
        hasher.combine(snapshot.assistant?.count ?? 0)
        hasher.combine(snapshot.thought?.count ?? 0)
        hasher.combine(snapshot.error)
        hasher.combine(snapshot.updatedAt)
        planFingerprint(snapshot.plan, into: &hasher)
        toolCallsFingerprint(snapshot.toolCalls, into: &hasher)
        permissionsFingerprint(snapshot.permissions, into: &hasher)
    }

    private static func eventFingerprint(_ event: SessionEvent, into hasher: inout Hasher) {
        hasher.combine(event.id)
        hasher.combine(event.seq ?? -1)
        hasher.combine(event.type)
        hasher.combine(event.at)
        hasher.combine(event.content?.count ?? 0)
        if let acp = event.acp {
            hasher.combine(acp.id)
            hasher.combine(acp.slug)
            hasher.combine(acp.title)
            hasher.combine(acp.parentID)
            hasher.combine(acp.agent)
            hasher.combine(acp.sessionID)
            hasher.combine(acp.state)
            hasher.combine(acp.stopReason)
            hasher.combine(acp.assistant?.count ?? 0)
            hasher.combine(acp.thought?.count ?? 0)
            hasher.combine(acp.error)
            planFingerprint(acp.plan, into: &hasher)
            toolCallsFingerprint(acp.toolCalls, into: &hasher)
            permissionsFingerprint(acp.permissions, into: &hasher)
        } else {
            hasher.combine("no-acp")
        }
        if let plan = event.plan {
            hasher.combine(plan.explanation?.count ?? 0)
            hasher.combine(plan.awaitingApproval ?? false)
            planFingerprint(plan.plan, into: &hasher)
        }
        if let permission = event.permission {
            permissionFingerprint(permission, into: &hasher)
        }
        if let artifact = event.artifact {
            hasher.combine(artifact.title)
            hasher.combine(artifact.artifactType)
            hasher.combine(artifact.widgetCode.count)
            hasher.combine(artifact.loadingMessages?.joined(separator: "\n"))
            hasher.combine(artifact.bytes ?? 0)
        }
    }

    private static func planFingerprint(_ entries: [PlanEntry]?, into hasher: inout Hasher) {
        hasher.combine(entries?.count ?? 0)
        for entry in entries ?? [] {
            hasher.combine(entry.content.count)
            hasher.combine(entry.status)
            hasher.combine(entry.priority)
        }
    }

    private static func toolCallsFingerprint(_ calls: [ACPToolCall]?, into hasher: inout Hasher) {
        hasher.combine(calls?.count ?? 0)
        for call in calls ?? [] {
            hasher.combine(call.id)
            hasher.combine(call.title)
            hasher.combine(call.status)
        }
    }

    private static func permissionsFingerprint(_ permissions: [ACPPermission]?, into hasher: inout Hasher) {
        hasher.combine(permissions?.count ?? 0)
        for permission in permissions ?? [] {
            permissionFingerprint(permission, into: &hasher)
        }
    }

    private static func permissionFingerprint(_ permission: ACPPermission, into hasher: inout Hasher) {
        hasher.combine(permission.id)
        hasher.combine(permission.sessionID)
        hasher.combine(permission.title)
        hasher.combine(permission.toolCallID)
        hasher.combine(permission.status)
        hasher.combine(permission.selectedOptionID)
        hasher.combine(permission.options?.count ?? 0)
        for option in permission.options ?? [] {
            hasher.combine(option.id)
            hasher.combine(option.name)
            hasher.combine(option.kind)
        }
        hasher.combine(permission.locations?.count ?? 0)
        for location in permission.locations ?? [] {
            hasher.combine(location.path)
            hasher.combine(location.line ?? 0)
        }
        hasher.combine(permission.questions?.count ?? 0)
        for question in permission.questions ?? [] {
            hasher.combine(question.id)
            hasher.combine(question.header)
            hasher.combine(question.question.count)
            hasher.combine(question.isOther ?? false)
            hasher.combine(question.isSecret ?? false)
            hasher.combine(question.options?.count ?? 0)
            for option in question.options ?? [] {
                hasher.combine(option.label)
                hasher.combine(option.description)
            }
        }
    }
}

private struct SessionLivenessIndicator: View {
    var session: JazSession
    var running: Bool
    var lastActivityAt: String?

    private var agentName: String {
        displayAgentName(session.runtimeRef?.agent ?? session.runtime)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let signal = SessionLiveness.signal(
                running: running,
                updatedAt: session.updatedAt,
                lastActivityAt: lastActivityAt,
                now: timeline.date
            )
            if signal.isVisible {
                HStack(spacing: 5) {
                    if signal.isStale {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 12, weight: .medium))
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(JazTheme.running)
                    }
                    Text(signal.isStale ? "\(agentName) is still marked running" : "\(agentName) is working")
                        .lineLimit(1)
                    Text(SessionLiveness.detailText(for: signal))
                        .font(JazFont.mono(11))
                        .lineLimit(1)
                        .monospacedDigit()
                }
                .font(JazFont.ui(12))
                .foregroundStyle(signal.isStale ? JazTheme.danger : JazTheme.ink3)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct SessionLivenessTail: View {
    var session: JazSession
    var lastActivityAt: String?

    var body: some View {
        HStack {
            SessionLivenessIndicator(
                session: session,
                running: true,
                lastActivityAt: lastActivityAt
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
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

private struct TokenUsageButton: View {
    var session: JazSession
    var usage: Usage
    @State private var open = false

    private var summary: UsageSummary {
        UsageSummary(usage: usage, session: session)
    }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(open ? JazTheme.primary : JazTheme.ink3)
                .frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Token usage")
        .popover(isPresented: $open, arrowEdge: .top) {
            TokenUsagePopover(summary: summary)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct TokenUsagePopover: View {
    var summary: UsageSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TokenUsageRow(label: "Input", value: formatTokens(summary.input))
            TokenUsageRow(label: "Output", value: formatTokens(summary.output))
            TokenUsageRow(label: "Cached", value: formatTokens(summary.cached))
            if summary.cacheWrite > 0 {
                TokenUsageRow(label: "Cache write", value: formatTokens(summary.cacheWrite))
            }
            if summary.reasoning > 0 {
                TokenUsageRow(label: "Reasoning", value: formatTokens(summary.reasoning))
            }
            if summary.context > 0 {
                Divider().overlay(JazTheme.borderDim)
                TokenUsageRow(label: "Context", value: summary.contextLabel)
                if let percent = summary.contextPercent {
                    HStack(spacing: 8) {
                        ProgressView(value: percent, total: 1)
                            .tint(JazTheme.primary)
                        Text("\(Int((percent * 100).rounded()))%")
                            .font(JazFont.mono(10, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                            .monospacedDigit()
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 220)
        .background(JazTheme.surface)
    }
}

private struct TokenUsageRow: View {
    var label: String
    var value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(label)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink2)
            Spacer(minLength: 12)
            Text(value)
                .font(JazFont.mono(12, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .monospacedDigit()
        }
    }
}

private enum TurnSection: Identifiable {
    case item(TimelineItem)
    case work([TimelineItem], duration: TimeInterval, key: String)

    var id: String {
        switch self {
        case let .item(item):
            return item.id
        case let .work(_, _, key):
            return key
        }
    }
}

private enum FindMatchState: Equatable {
    case none
    case passive
    case active
}

private struct FindMatchHighlight: ViewModifier {
    var state: FindMatchState

    func body(content: Content) -> some View {
        content
            .background {
                if state != .none {
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .fill(fill)
                        .padding(-6)
                }
            }
            .overlay {
                if state != .none {
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .strokeBorder(stroke, lineWidth: state == .active ? 1.25 : 0.75)
                        .padding(-6)
                }
            }
            .animation(.easeOut(duration: 0.16), value: state)
    }

    private var fill: Color {
        switch state {
        case .none: .clear
        case .passive: JazTheme.accentSoft.opacity(0.42)
        case .active: JazTheme.primarySoft.opacity(0.78)
        }
    }

    private var stroke: Color {
        switch state {
        case .none: .clear
        case .passive: JazTheme.accent.opacity(0.24)
        case .active: JazTheme.primary.opacity(0.58)
        }
    }
}

private struct MessageFocusHighlight: ViewModifier {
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

private struct EarlierHistoryButton: View {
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

private struct WorkSectionView: View {
    var items: [TimelineItem]
    var duration: TimeInterval
    var timeline: TimelineBuild
    var currentSessionID: String
    var active = false
    var forceOpen = false
    var findQuery = ""
    var findMatches: Set<String> = []
    var activeFindMatch: FindMatch?
    var onOpenSession: (String) -> Void = { _ in }
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }
    var onArtifactPrompt: (String) -> Void = { _ in }

    @State private var open = false

    private var effectiveOpen: Bool {
        open || forceOpen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                    Text("Worked for \(formatDuration(duration))")
                        .font(JazFont.ui(12, weight: .medium))
                }
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 4)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(effectiveOpen ? "Collapse work details" : "Expand work details")

            if effectiveOpen {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(items) { item in
                        switch item {
                        case let .message(message):
                            MessageBubble(
                                message: message,
                                sessionID: currentSessionID,
                                findHighlight: textFindHighlight(for: findState(for: item.id), itemID: item.id),
                                onOpenFileReference: onOpenFileReference,
                                onOpenWebURL: onOpenWebURL,
                                onArtifactPrompt: onArtifactPrompt
                            )
                            .modifier(FindMatchHighlight(state: findState(for: item.id)))
                                .id(item.id)
                        case .event, .tools:
                            EventRow(
                                item: item,
                                timeline: timeline,
                                currentSessionID: currentSessionID,
                                active: active,
                                findHighlight: textFindHighlight(for: findState(for: item.id), itemID: item.id),
                                onOpenSession: onOpenSession,
                                onOpenFileReference: onOpenFileReference,
                                onOpenWebURL: onOpenWebURL,
                                onArtifactPrompt: onArtifactPrompt
                            )
                            .modifier(FindMatchHighlight(state: findState(for: item.id)))
                                .id(item.id)
                        }
                    }
                }
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(JazTheme.border)
                        .frame(width: 1)
                }
                .transition(.opacity)
            }
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(1, Int(seconds.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let remainingSeconds = totalSeconds % 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(remainingSeconds)s" }
        return "\(remainingSeconds)s"
    }

    private func findState(for id: String) -> FindMatchState {
        guard findMatches.contains(id) else { return .none }
        return id == activeFindMatch?.id ? .active : .passive
    }

    private func textFindHighlight(for state: FindMatchState, itemID: String) -> TextFindHighlight? {
        let query = findQuery.trimmed
        guard state != .none, !query.isEmpty else { return nil }
        let activeOccurrence = state == .active && activeFindMatch?.id == itemID ? activeFindMatch?.occurrence : nil
        return TextFindHighlight(query: query, active: state == .active, activeOccurrence: activeOccurrence)
    }
}

private struct EmptyThreadView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left")
                .font(.system(size: 24, weight: .medium))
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

// MARK: - Token usage
// Mirrors jaz/frontend/.../components/session/TokenStats.tsx.

struct TokenUsageSheet: View {
    let usage: Usage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let usage, hasAnyTokens(usage) {
                        let input = computedInput(usage)
                        let total = computedTotal(usage)
                        statRow("Input", value: input)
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
                                if let window, window > 0 {
                                    let pct = min(100, max(0, Int(round(Double(context) / Double(window) * 100))))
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
                                .font(.system(size: 22))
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

    private func hasAnyTokens(_ usage: Usage) -> Bool {
        (usage.inputTokens ?? 0) +
            (usage.outputTokens ?? 0) +
            (usage.totalTokens ?? 0) +
            (usage.cachedInputTokens ?? 0) +
            (usage.cachedWriteTokens ?? 0) +
            (usage.reasoningOutputTokens ?? 0) +
            (usage.contextTokens ?? 0) > 0
    }

    // Mirrors `inputTokens(usage)` in jaz/frontend/.../lib/usageDaily.ts:
    // raw `input_tokens` from the API includes cached + cache-write, so
    // strip them out to show the net "fresh input" the user actually paid
    // first-time prompt rates for.
    private func computedInput(_ usage: Usage) -> Int {
        max(
            0,
            (usage.inputTokens ?? 0)
                - (usage.cachedInputTokens ?? 0)
                - (usage.cachedWriteTokens ?? 0)
        )
    }

    // Mirrors `totalUsageTokens(usage)` — sum the net input, both cache
    // buckets, and output. Ignore the API's `total_tokens` field because
    // providers compute it inconsistently.
    private func computedTotal(_ usage: Usage) -> Int {
        computedInput(usage)
            + (usage.cachedInputTokens ?? 0)
            + (usage.cachedWriteTokens ?? 0)
            + (usage.outputTokens ?? 0)
    }

    private func formatTokens(_ value: Int) -> String {
        if value == 0 { return "0" }
        if value < 1000 { return "\(value)" }
        if value < 1_000_000 {
            return String(format: "%.1fK", Double(value) / 1000)
        }
        return String(format: "%.2fM", Double(value) / 1_000_000)
    }
}

private struct ComposerDockHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
