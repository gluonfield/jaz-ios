import SwiftUI
import os
#if canImport(UIKit)
import UIKit
#endif

private let chatPerformanceLog = Logger(subsystem: "jaz.ios", category: "ChatPerformance")

private let initialVisibleTurns = 14
private let visibleTurnBatch = 24
private let initialVisibleItems = 90
private let visibleItemBatch = 120
private let initialVisibleSectionsPerTurn = 80
private let visibleTurnSectionBatch = 120
private let nearBottomThreshold: CGFloat = 80
private let bottomAnchorID = "bottom"
private let liveUserFindID = "live-turn:user"
private let liveAssistantFindID = "live-turn:assistant"

private func liveAttachmentSizeLabel(_ size: Int) -> String {
    if size < 1_024 { return "\(size) B" }
    if size < 1_024 * 1_024 { return "\(size / 1_024) KB" }
    return String(format: "%.1f MB", Double(size) / Double(1_024 * 1_024))
}

struct ChatView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var sessionID: String

    @State private var loading = true
    @State private var loadingPhase = "Loading thread"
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
    // Gates transcript visibility until the initial scroll-to-bottom settles, so
    // opening a thread doesn't flash the top of the content before it jumps down.
    @State private var transcriptReady = false
    @State private var showScrollToBottom = false
    @State private var voiceMode = false
    @State private var timelineCache = ChatTimelineCache()
    @State private var preparedTimelineEntry: ChatTimelineEntry?
    @State private var turnSectionLimits: [String: Int] = [:]
    @State private var pendingMessageFocus: PendingMessageFocus?
    @State private var highlightedMessageSeq: Int?
    @State private var highlightedMessageToken: UUID?
    @FocusState private var findFocused: Bool

    private var detail: ThreadDetail? {
        sessionStore.details[sessionID]
    }

    private var detailRevision: Int {
        sessionStore.detailRevisions[sessionID] ?? 0
    }

    private var latestLoadedEventSeq: Int? {
        detail?.events.compactMap(\.seq).max()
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

    private var timelineTaskKey: ChatTimelineSignature? {
        timelineRequest(for: detail)?.signature
    }

    private var timelineNeedsBlockingPreparation: Bool {
        guard let request = timelineRequest(for: detail) else { return false }
        return timelineEntryToDisplay(for: request) == nil
    }

    private var livenessLastActivity: ParsedTimestamp? {
        var latest = detail?.latestActivity
        latest = ParsedTimestamp.latest(latest, streams.latestEventActivity(for: sessionID))
        if let liveTurn {
            latest = ParsedTimestamp.latest(
                latest,
                ParsedTimestamp(raw: ISODate.format(liveTurn.at), date: liveTurn.at)
            )
        }
        return latest
    }

    private var livenessUpdatedAt: ParsedTimestamp? {
        detail?.sessionUpdated ?? session.flatMap { ParsedTimestamp(raw: $0.updatedAt) }
    }

    private var locallyRunning: Bool {
        streams.isStreaming(sessionID: sessionID) ||
            streams.isCancelling(sessionID: sessionID) ||
            liveTurn != nil
    }

    private var remotelyMarkedRunning: Bool {
        let status = session?.status.trimmed.lowercased() ?? ""
        if status == "running" { return true }
        // A persisted idle/error status is authoritative — ignore a stale ACP
        // runtime `acpState: running` left behind by an orphaned session. The
        // backend can leave the live ACP state "running" after a turn ends and,
        // unlike desktop's backend, may not clear it; trusting it showed a false
        // "<agent> is working" on threads that are actually idle.
        if status == "idle" || status == "error" { return false }
        return acpStateRunning
    }

    private var remoteRunSignal: SessionRunSignal {
        SessionLiveness.signal(
            running: remotelyMarkedRunning,
            updatedAtDate: livenessUpdatedAt?.date,
            lastActivityDate: livenessLastActivity?.date
        )
    }

    private var running: Bool {
        locallyRunning || remoteRunSignal.countsAsCurrentWork
    }

    private var shouldSubscribeSessionEvents: Bool {
        locallyRunning || remoteRunSignal.countsAsCurrentWork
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
        session?.isACP == true
    }

    var body: some View {
        bodyContent
            .background(JazTheme.bg.ignoresSafeArea())
            // No title at the top of the thread page — keep the nav bar chrome
            // (back button + toolbar actions) but show no title text.
            .navigationTitle("")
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
            .overlay(alignment: .top) {
                // The bar is its own isolated overlay with a locally-scoped
                // opacity animation. It must NOT carry a body-level
                // `.animation(value: loading)` — that would animate the whole
                // skeleton→transcript swap and freeze the main thread when a
                // large thread finishes loading.
                let blocksVisibleTranscript = (loading && detail == nil) || timelineNeedsBlockingPreparation
                ThreadLoadingBar(active: blocksVisibleTranscript)
                    .opacity(blocksVisibleTranscript ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.25), value: blocksVisibleTranscript)
            }
        .onChange(of: sessionID) { _, _ in
            visibleHistoryCount = groupTurns ? initialVisibleTurns : initialVisibleItems
            timelineCache.reset()
            preparedTimelineEntry = nil
            turnSectionLimits = [:]
            queueError = nil
            archivedActionError = nil
            restoringArchived = false
            showContext = false
            contextFileReference = nil
            contextPreviewURL = nil
            transcriptNearBottom = true
            transcriptReady = false
            showScrollToBottom = false
            voiceMode = false
            pendingMessageFocus = nil
            highlightedMessageSeq = nil
            highlightedMessageToken = nil
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            composerDock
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
            let loadStart = Date()
            let hadDetailBeforeLoad = detail != nil
            loadingPhase = "Loading thread"
            loading = true
            await sessionStore.loadThread(id: sessionID)
            syncEventSubscription()
            let loadMS = chatElapsedMilliseconds(since: loadStart)
            chatPerformanceLog.info(
                "thread_open_load session=\(sessionID, privacy: .public) had_detail_before_load=\(hadDetailBeforeLoad, privacy: .public) elapsed_ms=\(loadMS, privacy: .public)"
            )
            loadingPhase = "Preparing transcript"
            loading = false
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
        .task(id: timelineTaskKey) {
            await prepareTimelineForCurrentState()
        }
        .onChange(of: shouldSubscribeSessionEvents) { _, _ in
            syncEventSubscription()
        }
        .onChange(of: navigation.messageFocusRequests[sessionID]?.token) { _, _ in
            consumePendingMessageFocus()
        }
        .onDisappear {
            streams.disconnectEvents(for: sessionID)
        }
    }

    private func syncEventSubscription() {
        if shouldSubscribeSessionEvents {
            streams.subscribeEvents(for: sessionID, afterSeq: latestLoadedEventSeq)
        } else {
            streams.disconnectEvents(for: sessionID)
        }
    }

    private var queuedPrompts: [QueuedMessage] {
        sessionStore.queuedMessages(for: sessionID)
    }

    private var steerDisabled: Bool {
        running && session?.isACP != true
    }

    private var planAvailable: Bool {
        guard let detail else { return true }
        guard detail.session.isACP else { return true }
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
        return !session.isACP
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
                            .font(.jazSystem(12, weight: .semibold))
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
                                .font(.jazSystem(10, weight: .bold))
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
        guard let entry = timelineEntryToDisplay(for: timelineRequest(for: detail))
        else { return nil }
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
        let latestUserAt = detail.latestUserMessage?.date.timeIntervalSince1970 ?? 0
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
                .font(.jazSystem(13, weight: .medium))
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
                    .font(.jazSystem(11, weight: .bold))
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
                    .font(.jazSystem(11, weight: .bold))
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
                    .font(.jazSystem(11, weight: .bold))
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
        guard findOpen, !query.isEmpty, detail != nil else { return [] }
        let renderSeparateLive = shouldRenderSeparateLiveTurn
        guard let entry = timelineEntryToDisplay(for: timelineRequest(for: detail))
        else { return [] }
        return cachedFindMatches(in: entry, query: query) +
            (renderSeparateLive ? liveFindMatches(liveTurn: liveTurn, query: query) : [])
    }

    @ViewBuilder
    private var bodyContent: some View {
        if loading && detail == nil {
            TimelinePreparingView(message: loadingPhase)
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
            if let request = timelineRequest(for: detail),
               let entry = timelineEntryToDisplay(for: request) {
                transcript(detail, entry: entry)
                    .id(sessionID)
            } else {
                TimelinePreparingView(message: loading ? "Refreshing thread" : loadingPhase)
            }
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func transcript(_ detail: ThreadDetail, entry: ChatTimelineEntry) -> some View {
        let grouped = groupTurns
        let renderSeparateLiveTurn = shouldRenderSeparateLiveTurn
        let liveTurnRevision = streams.liveTurnRevision(for: sessionID)
        let timeline = entry.timeline
        let trimmedFindQuery = findQuery.trimmed
        let findActive = findOpen && !trimmedFindQuery.isEmpty
        let historyCount = grouped ? timeline.turns.count : timeline.items.count
        let baselineVisibleHistory = grouped ? initialVisibleTurns : initialVisibleItems
        let historyBatchSize = grouped ? visibleTurnBatch : visibleItemBatch
        let focusedMessageSeq = pendingMessageFocus?.seq ?? highlightedMessageSeq
        let focusVisibleCount = focusedMessageSeq
            .flatMap { entry.visibleHistoryCountToIncludeMessage(seq: $0, grouped: grouped) } ?? 0
        let effectiveVisibleCount = min(
            historyCount,
            max(visibleHistoryCount, baselineVisibleHistory, focusVisibleCount)
        )
        let historyStart = findActive ? 0 : max(0, historyCount - effectiveVisibleCount)
        let hiddenHistoryCount = historyStart
        let visibleItems = timeline.items.dropFirst(historyStart)
        let visibleTurns = timeline.turns.dropFirst(historyStart)
        let findMatches = findActive
            ? cachedFindMatches(in: entry, query: trimmedFindQuery) +
                (renderSeparateLiveTurn ? liveFindMatches(liveTurn: liveTurn, query: trimmedFindQuery) : [])
            : []
        let findMatchIDs = findActive ? Set(findMatches.map(\.id)) : []
        let activeFindMatch = findActive ? normalizedMatch(findMatches) : nil
        let activeMatchID = activeFindMatch?.id
        let bottomPadding = transcriptBottomPadding
        let timelineEmpty = timeline.items.isEmpty && timeline.anchored.isEmpty && (liveTurn == nil || !renderSeparateLiveTurn)
        let roundedBottomPadding = Int(bottomPadding.rounded())
        let contentVersion = "\(entry.signature.detailRevision):\(entry.signature.liveEventRevision):\(entry.signature.syntheticMessageRevision):\(liveTurnRevision):\(queuedPrompts.count):\(running):\(roundedBottomPadding)"
        let livenessUpdatedAtDate = detail.sessionUpdated?.date ?? ISODate.parse(detail.session.updatedAt)
        let livenessLastActivityDate = livenessLastActivity?.date
        let showsLivenessTail = grouped && running && !(liveTurn != nil && renderSeparateLiveTurn) && session != nil

        return ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: 0) {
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
                                ForEach(visibleTurns.indices, id: \.self) { turnIndex in
                                    let turn = timeline.turns[turnIndex]
                                    turnView(
                                        turn,
                                        entry: entry,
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
                            } else if showsLivenessTail, let session {
                                SessionLivenessTail(
                                    session: session,
                                    updatedAtDate: livenessUpdatedAtDate,
                                    lastActivityDate: livenessLastActivityDate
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
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity)

                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchorID)
                    }
                    .padding(.bottom, bottomPadding)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    TapGesture().onEnded {
                        dismissKeyboard()
                    }
                )
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.visibleRect.maxY >= max(0, geometry.contentSize.height - nearBottomThreshold)
                } action: { _, isNearBottom in
                    transcriptNearBottom = isNearBottom
                    showScrollToBottom = !isNearBottom && !findActive
                }
                // Mask the transcript only — the scroll-to-bottom button below is
                // a ZStack sibling and must stay crisp. The bottom fade is small so
                // it dissolves content into the composer / home-indicator safe area
                // without reaching the latest message resting at the composer top.
                .jazScrollEdgeFade(top: 104, bottom: 72)
                .opacity(transcriptReady ? 1 : 0)
                .allowsHitTesting(transcriptReady)

                let scrollButtonVisible = showScrollToBottom && !findActive
                Button {
                    scrollToBottom(proxy, animated: false, retry: true)
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.jazSystem(15, weight: .bold))
                        .foregroundStyle(JazTheme.ink)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(JazTheme.surface))
                        .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                }
                .buttonStyle(PressableButtonStyle())
                .contentShape(Circle())
                .highPriorityGesture(
                    TapGesture().onEnded {
                        scrollToBottom(proxy, animated: false, retry: true)
                    }
                )
                .padding(.bottom, 6)
                .opacity(scrollButtonVisible ? 1 : 0)
                .scaleEffect(scrollButtonVisible ? 1 : 0.85)
                .allowsHitTesting(scrollButtonVisible)
                .animation(.easeOut(duration: 0.16), value: scrollButtonVisible)
                .accessibilityHidden(!scrollButtonVisible)
                .accessibilityLabel("Jump to latest message")
            }
            .refreshable {
                await sessionStore.loadThread(id: sessionID, force: true)
            }
            .onAppear {
                visibleHistoryCount = effectiveVisibleCount
                if !focusPendingMessageIfPossible(proxy: proxy, entry: entry, grouped: grouped) {
                    scrollToBottom(proxy, animated: false, retry: true)
                }
                revealTranscript()
            }
            .onChange(of: grouped) { _, isGrouped in
                visibleHistoryCount = isGrouped ? initialVisibleTurns : initialVisibleItems
                scrollToBottom(proxy, animated: false, retry: true)
            }
            .onChange(of: historyCount) { oldCount, nextCount in
                if nextCount > oldCount && !transcriptNearBottom && !findActive {
                    visibleHistoryCount = min(nextCount, visibleHistoryCount + (nextCount - oldCount))
                } else {
                    visibleHistoryCount = min(nextCount, max(visibleHistoryCount, baselineVisibleHistory))
                }
                focusPendingMessageIfPossible(proxy: proxy, entry: entry, grouped: grouped)
            }
            // Two observers: matchID changes when the active match moves to
            // a different message; findIndex changes on Next/Prev even when
            // multiple matches share the same message id. Both end the same
            // way — re-anchor the active match in view.
            .onChange(of: activeMatchID) { _, id in
                guard let id else { return }
                showScrollToBottom = false
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: activeFindIndex) { _, _ in
                guard let id = activeMatchID else { return }
                showScrollToBottom = false
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: pendingMessageFocus?.token) { _, _ in
                focusPendingMessageIfPossible(proxy: proxy, entry: entry, grouped: grouped)
            }
            .onChange(of: contentVersion) { _, _ in
                guard !findActive else { return }
                if focusPendingMessageIfPossible(proxy: proxy, entry: entry, grouped: grouped) {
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

    private func timelineRequest(for detail: ThreadDetail?) -> ChatTimelineRequest? {
        guard let detail else { return nil }
        let includeLiveEvents = preparedTimelineEntry?.signature.sessionID == sessionID && running
        let liveEvents = includeLiveEvents ? streams.events(for: sessionID) : []
        let renderedMessages = timelineMessages(for: detail)
        let liveTurnRevision = streams.liveTurnRevision(for: sessionID)
        let syntheticMessageRevision = renderedMessages.count == detail.messages.count ? 0 : liveTurnRevision
        let signature = ChatTimelineSignature(
            sessionID: sessionID,
            detailRevision: detailRevision,
            liveEventRevision: includeLiveEvents ? streams.liveEventRevision(for: sessionID) : 0,
            syntheticMessageRevision: syntheticMessageRevision,
            renderedMessageCount: renderedMessages.count
        )
        return ChatTimelineRequest(
            signature: signature,
            messages: renderedMessages,
            detail: detail,
            liveEvents: liveEvents,
            sessionID: sessionID
        )
    }

    private func timelineEntryToDisplay(for request: ChatTimelineRequest?) -> ChatTimelineEntry? {
        guard let request,
              let entry = preparedTimelineEntry,
              entry.signature.sessionID == request.sessionID
        else { return nil }
        if entry.signature == request.signature {
            return entry
        }
        return entry
    }

    private func prepareTimelineForCurrentState() async {
        guard let request = timelineRequest(for: detail) else {
            preparedTimelineEntry = nil
            return
        }
        guard preparedTimelineEntry?.signature != request.signature else { return }
        loadingPhase = "Preparing transcript"
        let backgroundRefresh = timelineEntryToDisplay(for: request) != nil
        if backgroundRefresh {
            do {
                try await Task.sleep(for: .milliseconds(160))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  timelineTaskKey == request.signature
            else { return }
        }

        let prepareStart = Date()
        let entry = await Task.detached(priority: .userInitiated) {
            ChatTimelineCache.buildEntry(
                messages: request.messages,
                detail: request.detail,
                liveEvents: request.liveEvents,
                sessionID: request.sessionID,
                signature: request.signature
            )
        }.value

        guard !Task.isCancelled,
              timelineTaskKey == request.signature
        else { return }

        preparedTimelineEntry = entry
        turnSectionLimits = turnSectionLimits.filter { turnID, _ in
            entry.timeline.turns.contains { $0.id == turnID }
        }
        let prepareMS = chatElapsedMilliseconds(since: prepareStart)
        chatPerformanceLog.info(
            "thread_open_timeline session=\(request.sessionID, privacy: .public) elapsed_ms=\(prepareMS, privacy: .public) messages=\(request.messages.count, privacy: .public) events=\(request.detail.events.count, privacy: .public) items=\(entry.timeline.items.count, privacy: .public) turns=\(entry.timeline.turns.count, privacy: .public) anchored=\(entry.timeline.anchored.count, privacy: .public)"
        )
    }

    private func firstVisibleHistoryAnchorID<Turns: Collection, Items: Collection>(
        grouped: Bool,
        visibleTurns: Turns,
        visibleItems: Items
    ) -> String? where Turns.Element == TimelineTurn, Items.Element == TimelineItem {
        if grouped {
            guard let turn = visibleTurns.first else { return nil }
            return turn.opener?.id ?? turn.items.first?.id
        }
        return visibleItems.first?.id
    }

    private var transcriptBottomPadding: CGFloat {
        // `safeAreaBar(.bottom)` already reserves the composer height. Extra
        // padding after the bottom marker creates a reachable empty region.
        0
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

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool, retry: Bool = false) {
        let action = {
            proxy.scrollTo(bottomAnchorID, anchor: .bottom)
        }
        if animated {
            withAnimation(.easeOut(duration: 0.22), action)
        } else {
            action()
        }
        if retry {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: action)
        }
    }

    /// Reveal the transcript once the initial scroll-to-bottom has settled (just
    /// after the `scrollToBottom` retry), so the first paint is already at the
    /// bottom rather than flashing the top and visibly jumping down. Keep this
    /// instant: an entrance fade makes opening threads feel slower.
    private func revealTranscript() {
        guard !transcriptReady else { return }
        let target = sessionID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            // Ignore a stale reveal from a thread we've since navigated away from.
            guard sessionID == target, !transcriptReady else { return }
            transcriptReady = true
        }
    }

    private func dismissKeyboard() {
        findFocused = false
#if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
#endif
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
        entry: ChatTimelineEntry,
        grouped: Bool
    ) -> Bool {
        guard let request = pendingMessageFocus,
              let targetID = entry.messageItemID(seq: request.seq)
        else { return false }

        if let requiredVisibleCount = entry.visibleHistoryCountToIncludeMessage(seq: request.seq, grouped: grouped) {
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
        entry: ChatTimelineEntry,
        timeline: TimelineBuild,
        active: Bool,
        findActive: Bool,
        findMatches: Set<String>,
        activeFindMatch: FindMatch?
    ) -> some View {
        let activeMatchID = activeFindMatch?.id
        let allSections = entry.sections(for: turn, active: active)
        let visibleLimit = turnSectionLimit(for: turn, sectionCount: allSections.count, findActive: findActive)
        let hiddenSectionCount = max(0, allSections.count - visibleLimit)
        let sections = allSections.dropFirst(hiddenSectionCount)
        VStack(alignment: .leading, spacing: 18) {
            if hiddenSectionCount > 0 {
                EarlierHistoryButton(hiddenCount: hiddenSectionCount, unit: "events in this turn") {
                    revealMoreSections(in: turn, sectionCount: allSections.count, currentLimit: visibleLimit)
                }
            }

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
                    .id(section.id)
                }
            }
        }
    }

    private func turnSectionLimit(for turn: TimelineTurn, sectionCount: Int, findActive: Bool) -> Int {
        guard !findActive else { return sectionCount }
        return min(sectionCount, turnSectionLimits[turn.id] ?? initialVisibleSectionsPerTurn)
    }

    private func revealMoreSections(in turn: TimelineTurn, sectionCount: Int, currentLimit: Int) {
        turnSectionLimits[turn.id] = min(sectionCount, currentLimit + visibleTurnSectionBatch)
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

}

private struct ArchivedHeaderBadge: View {
    var body: some View {
        Label {
            Text("archived")
                .lineLimit(1)
        } icon: {
            Image(systemName: "archivebox")
                .font(.jazSystem(9, weight: .semibold))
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
                        if restoring {
                            ProgressView()
                                .controlSize(.small)
                                .tint(JazTheme.onPrimary)
                        } else {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.jazSystem(12, weight: .semibold))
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
                    if pending && !clarifying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.primary)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.jazSystem(12, weight: .bold))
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
                                .font(.jazSystem(12, weight: .bold))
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
            createdAt: ISODate.format(at)
        )
    }
}

private struct SessionLivenessIndicator: View {
    var session: JazSession
    var running: Bool
    var updatedAtDate: Date?
    var lastActivityDate: Date?

    private var agentName: String {
        displayAgentName(session.runtimeRef?.agent ?? session.runtime)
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
                HStack(spacing: 5) {
                    if signal.isStale {
                        Image(systemName: "exclamationmark.circle")
                            .font(.jazSystem(12, weight: .medium))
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
    var updatedAtDate: Date?
    var lastActivityDate: Date?

    var body: some View {
        HStack {
            SessionLivenessIndicator(
                session: session,
                running: true,
                updatedAtDate: updatedAtDate,
                lastActivityDate: lastActivityDate
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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
                .font(.jazSystem(14, weight: .medium))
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
                        .font(.jazSystem(10, weight: .bold))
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

private struct TimelinePreparingView: View {
    var message: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(JazTheme.primary)
                    Text(message)
                        .font(JazFont.ui(12, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                }
                SkeletonRows(count: 8)
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private func chatElapsedMilliseconds(since start: Date) -> Int {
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

    private func hasAnyTokens(_ usage: Usage) -> Bool {
        (usage.inputTokens ?? 0) +
            (usage.outputTokens ?? 0) +
            (usage.totalTokens ?? 0) +
            (usage.cachedInputTokens ?? 0) +
            (usage.cachedWriteTokens ?? 0) +
            (usage.reasoningOutputTokens ?? 0) +
            (usage.contextTokens ?? 0) > 0
    }

    // Net "fresh input" excludes the cache lines that show up in their own
    // rows below — otherwise we'd double-count.
    private func computedInput(_ usage: Usage) -> Int {
        max(
            0,
            (usage.inputTokens ?? 0)
                - (usage.cachedInputTokens ?? 0)
                - (usage.cachedWriteTokens ?? 0)
        )
    }

    private func computedTotal(_ usage: Usage) -> Int {
        computedInput(usage)
            + (usage.cachedInputTokens ?? 0)
            + (usage.cachedWriteTokens ?? 0)
            + (usage.outputTokens ?? 0)
    }
}

/// Slim indeterminate top progress bar shown while a thread loads or refreshes.
/// A short segment sweeps across a faint track — non-blocking, fixed height so
/// it never shifts the transcript, and silent feedback for background refreshes
/// of already-cached threads.
private struct ThreadLoadingBar: View {
    var active: Bool
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            Capsule()
                .fill(JazTheme.primary)
                .frame(width: width * 0.35)
                .offset(x: -width * 0.35 + width * 1.35 * phase)
        }
        .frame(height: 2)
        .frame(maxWidth: .infinity)
        .background(JazTheme.primary.opacity(0.12))
        .clipped()
        .onAppear { updateSweep(active) }
        .onChange(of: active) { _, active in updateSweep(active) }
    }

    // Only run the repeating sweep while loading. The bar stays in the tree
    // (opacity-controlled) so its fade can be scoped locally, but an idle
    // repeatForever animation would otherwise run for the life of the view.
    private func updateSweep(_ active: Bool) {
        if active {
            phase = 0
            withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: false)) {
                phase = 1
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { phase = 0 }
        }
    }
}
