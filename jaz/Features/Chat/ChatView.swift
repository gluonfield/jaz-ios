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
/// Threads up to this size build their timeline within a frame, so they open
/// at once instead of behind the opening outline while the background build runs.
private let immediateTimelineItemLimit = 24
private func liveAssistantFindID(_ turn: LiveTurn) -> String {
    "live-turn:assistant:\(turn.sendID.uuidString)"
}

private struct ThreadSwarmKey: Hashable {
    let sessionID: String
    let repository: ObjectIdentifier?
    let enabled: Bool
    let revision: Int
}

private struct PluginViewsKey: Hashable {
    var sessionID: String
    var running: Bool
}

struct ChatView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThreadContextStore.self) private var threadContext
    @Environment(StreamCoordinator.self) private var streams
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var sessionID: String

    @State private var swarmSnapshot: (repository: ObjectIdentifier, thread: String, overview: SwarmOverview)?
    @State private var loading = true
    @State private var visibleHistoryCount = 0
    @State private var findOpen = false
    @State private var findQuery = ""
    @State private var findSelection = ThreadFindSelection()
    @State private var findScroll = ThreadFindScroll()
    @State private var queueError: String?
    @State private var queueContext = UUID()
    @State private var archivedActionError: String?
    @State private var restoringArchived = false
    @State private var contentDestination: ThreadContentDestination?
    @State private var showTokenUsage = false
    @State private var transcriptNearBottom = true
    @State private var transcriptScrollPosition = ScrollPosition(idType: String.self)
    @State private var transcriptScrollPolicy = TranscriptScrollPolicy()
    @State private var voiceMode = false
    @State private var timelineCache = ChatTimelineCache()
    @State private var preparedTimelineEntry: ChatTimelineEntry?
    @State private var turnSectionLimits: [String: Int] = [:]
    @State private var historyPrependAnchor: String?
    @State private var toolArrivals = ToolArrivals()
    @State private var imageRefreshGeneration = 0
    @State private var messageActions = MessageInteractionState()
    @FocusState private var findFocused: Bool

    private var detail: ThreadDetail? {
        sessionStore.details[sessionID]
    }

    private var detailRevision: Int {
        sessionStore.detailRevisions[sessionID] ?? 0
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

    /// The messages sent from this device that the thread has not stored
    /// yet: those sent here, or the first message of a thread started from
    /// New Chat that the backend has not recorded.
    private var sendingTurns: [LiveTurn] {
        let sends = streams.sends(for: sessionID)
        guard sends.isEmpty, let initial = sessionStore.initialTurn(for: sessionID), initial.isShown else { return sends }
        return [initial]
    }

    private var timelineTaskKey: ChatTimelineSignature? {
        timelineRequest(for: detail)?.signature
    }

    /// Desktop's "Starting <agent>": the backend reports the agent starting and
    /// it has not produced anything for this turn yet.
    private var agentStarting: Bool {
        detail?.acpState == "starting" &&
            !streams.events(for: sessionID).contains { $0.acp?.id == sessionID }
    }

    private var runPolicy: ChatRunPolicy {
        ChatRunPolicy.current(sessionID: sessionID, session: session, detail: detail, streams: streams)
    }

    private var cancelling: Bool {
        streams.isCancelling(sessionID: sessionID)
    }

    private var groupTurns: Bool {
        session?.isACP == true
    }

    private var swarmOverview: SwarmOverview? {
        guard connection.supportsSwarm, let repository = connection.repository,
              let swarmSnapshot, swarmSnapshot.repository == ObjectIdentifier(repository),
              swarmSnapshot.thread == sessionID else { return nil }
        return swarmSnapshot.overview
    }

    private func loadSwarmOverview() async {
        guard connection.supportsSwarm, let repository = connection.repository,
              let api = repository.swarmAPI else {
            swarmSnapshot = nil
            return
        }
        do {
            let overview = try await api.overview(sessionID: sessionID)
            try Task.checkCancellation()
            guard connection.repository === repository else { return }
            swarmSnapshot = overview.map { (ObjectIdentifier(repository), sessionID, $0) }
        } catch {
            // A temporary refresh failure preserves the visible board.
        }
    }

    var body: some View {
        ThreadScaffold {
            bodyContent
        } dock: {
            composerDock
        }
            .background(JazTheme.bg.ignoresSafeArea())
            .modifier(MessageInteractionHost(
                threadID: sessionID, state: messageActions,
                onNavigate: { transcriptScrollPolicy.stopFollowing() }
            ))
            // No title at the top of the thread page — keep the nav bar chrome
            // (back button + toolbar actions) but show no title text.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ThreadToolbar(
                    findOpen: findOpen,
                    canCreateChat: connection.canWriteWorkspace,
                    onNewChat: { navigation.showNewChat() },
                    onFind: toggleFind,
                    onShowOverview: { contentDestination = .overview },
                    onShowSwarm: swarmOverview == nil ? nil : { contentDestination = .swarm },
                    onShowFiles: { contentDestination = .files },
                    onShowPreview: { contentDestination = .preview(nil) },
                    onShowTokenUsage: { showTokenUsage = true },
                    pluginViews: threadContext.pluginViews[sessionID] ?? [],
                    onShowPluginView: { contentDestination = .view($0) }
                )
            }
            .environment(\.openPluginView, OpenPluginViewAction(sessionID: sessionID) { contentDestination = .view($0) })
            .environment(\.openPublishedApp, OpenPublishedAppAction(sessionID: sessionID) { contentDestination = .app($0) })
            .safeAreaBar(edge: .top, spacing: 0) {
                if findOpen {
                    findBar
                }
            }
        .onChange(of: sessionID) { previousSessionID, _ in
            closeFind()
            queueContext = UUID()
            streams.disconnectEvents(for: previousSessionID)
            visibleHistoryCount = groupTurns ? initialVisibleTurns : initialVisibleItems
            timelineCache.reset()
            preparedTimelineEntry = nil
            turnSectionLimits = [:]
            queueError = nil
            archivedActionError = nil
            restoringArchived = false
            contentDestination = nil
            swarmSnapshot = nil
            transcriptNearBottom = true
            transcriptScrollPosition = ScrollPosition(idType: String.self)
            transcriptScrollPolicy.reset()
            voiceMode = false
            historyPrependAnchor = nil
        }
        .sheet(item: $contentDestination) { destination in
            ThreadContentSheet(
                sessionID: sessionID,
                destination: destination,
                swarmOverview: swarmOverview,
                onSwarmUnavailable: { swarmSnapshot = nil },
                agentState: pluginViewAgentState,
                onSendPrompt: { text, attachments in sendComposerMessage(text, false, attachments) }
            )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .task(id: ThreadSwarmKey(
            sessionID: sessionID, repository: connection.repository.map(ObjectIdentifier.init), enabled: connection.supportsSwarm,
            revision: streams.swarmRevisions[sessionID, default: 0]
        )) {
            await loadSwarmOverview()
        }
        // A view shown during a turn is in the thread's menu once the turn ends.
        .task(id: PluginViewsKey(sessionID: sessionID, running: runPolicy.running)) {
            await threadContext.loadPluginViews(sessionID: sessionID)
        }
        .sheet(isPresented: $showTokenUsage) {
            TokenUsageSheet(usage: session?.usage)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .voiceMode(isPresented: $voiceMode, sessionID: sessionID)
        .task(id: sessionID) {
            let loadStart = Date()
            let hadDetailBeforeLoad = detail != nil
            let priorUpdatedAt = detail?.session.updatedAt
            let priorLatestEventSeq = detail?.latestEventSeq
            loading = true
            await streams.openThread(sessionID)
            guard !Task.isCancelled else { return }
            if hadDetailBeforeLoad,
               detail?.session.updatedAt != priorUpdatedAt || detail?.latestEventSeq != priorLatestEventSeq {
                TranscriptImageStore.shared.forgetSessionFiles(sessionID: sessionID)
                imageRefreshGeneration += 1
            }
            let loadMS = chatElapsedMilliseconds(since: loadStart)
            chatPerformanceLog.info(
                "thread_open_load session=\(sessionID, privacy: .public) had_detail_before_load=\(hadDetailBeforeLoad, privacy: .public) elapsed_ms=\(loadMS, privacy: .public)"
            )
            loading = false
            consumePendingMessageFocus()
            if navigation.takePendingVoice(for: sessionID), voiceAvailable {
                voiceMode = true
            }
        }
        .task(id: timelineTaskKey) {
            await prepareTimelineForCurrentState()
        }
        .onChange(of: navigation.messageFocusRequests[sessionID]?.token) { _, _ in
            consumePendingMessageFocus()
        }
        .onChange(of: navigation.voiceRequestVersion) { _, _ in
            if navigation.takePendingVoice(for: sessionID), voiceAvailable {
                voiceMode = true
            }
        }
        .onDisappear {
            streams.disconnectEvents(for: sessionID)
        }
    }

    private var queuedPrompts: [QueuedMessage] {
        sessionStore.queuedMessages(for: sessionID)
    }

    private var steerDisabled: Bool {
        if connection.isCloud { return !runPolicy.running }
        return runPolicy.showsCurrentWork && session?.isACP != true
    }

    private var planAvailable: Bool {
        guard !connection.isCloud else { return false }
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
        guard connection.supportsVoice, let session else { return false }
        return session.archived != true
    }

    private var composerDock: some View {
        let timeline = detail.flatMap { timelineEntryToDisplay(for: timelineRequest(for: $0)) }?.timeline
        let decision = timeline.flatMap { currentPlanDecision(in: $0) }
        let goal = isArchived ? nil : timeline?.activeGoal(recorded: detail?.session.goal)

        return VStack(spacing: 8) {
            if !connection.canWriteWorkspace {
                ReadOnlyWorkspaceDock()
                    .padding(.horizontal, 12)
            } else if isArchived {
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
                if let goal {
                    GoalStatusBar(goal: goal)
                        .padding(.horizontal, 12)
                }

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
                    prompts: connection.supportsQueueControls ? queuedPrompts : [],
                    steerDisabled: steerDisabled,
                    textOnlySteer: connection.isCloud,
                    onSteer: { id in
                        await applyQueueMutation { await sessionStore.steerQueuedPrompt(sessionID: sessionID, id: id) }
                    },
                    onDelete: { id in
                        await applyQueueMutation { await sessionStore.deleteQueuedPrompt(sessionID: sessionID, id: id) }
                    },
                    onEdit: { id, text in
                        await applyQueueMutation { await sessionStore.editQueuedPrompt(sessionID: sessionID, id: id, text: text) }
                    },
                    onReorder: { ids in
                        await applyQueueMutation { await sessionStore.reorderQueuedPrompts(sessionID: sessionID, ids: ids) }
                    }
                )
                .id(sessionID)
                .padding(.horizontal, 12)

                ChatComposer(
                    sessionID: sessionID,
                    fileRoot: fileMentionRoot,
                    // Non-decayed so the queue icon / stop button match the actual
                    // queue-vs-send behaviour in `sendComposerMessage`.
                    running: runPolicy.running,
                    stopping: cancelling,
                    planAvailable: planAvailable,
                    onSend: { text, plan, attachments, _ in sendComposerMessage(text, plan, attachments) },
                    onSendNow: connection.supportsQueueControls && !steerDisabled
                        ? { text, plan, attachments, _ in sendComposerMessage(text, plan, attachments, now: true) } : nil,
                    textOnlySteer: connection.isCloud,
                    onVoice: voiceAvailable ? { voiceMode = true } : nil,
                    onCancel: {
                        Task { await streams.cancel(sessionID: sessionID) }
                    }
                )
                .equatable()
                .id(sessionID)
            }
        }
        .padding(.top, dockTopPadding(decision: decision, goal: goal))
        // The queue's own rows animate; this carries the dock's gap with them.
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: queuedPrompts.isEmpty)
    }

    private func dockTopPadding(decision: TimelinePlanDecision?, goal: ThreadGoal?) -> CGFloat {
        if !connection.canWriteWorkspace || isArchived || !queuedPrompts.isEmpty || queueError != nil || decision != nil || goal != nil {
            return 10
        }
        return 0
    }

    private func currentPlanDecision(in timeline: TimelineBuild) -> TimelinePlanDecision? {
        guard !isArchived else { return nil }
        guard let detail else { return nil }
        guard let decision = timeline.latestPlanDecision,
              decision.surface.awaitingApproval,
              decision.surface.approvalSessionID?.trimmed.isEmpty == false,
              // A plan asked as a permission is answered here while it waits.
              decision.surface.approvalRequestID.map(timeline.pendingPermissionIDs.contains) ?? true,
              timeline.blockingPermissionIDs.isEmpty,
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

    private func sendComposerMessage(
        _ text: String, _ planRequested: Bool, _ attachments: [AttachmentUpload],
        now: Bool = false
    ) {
        guard connection.canWriteWorkspace else { return }
        guard !isArchived else {
            archivedActionError = "Restore this thread before sending a message."
            return
        }
        if runPolicy.messageDisposition == .queue {
            // A prompt the server does not take stays in the chat, marked not
            // sent, so it needs no notice of its own.
            queueError = nil
            streams.queueMessage(
                sessionID: sessionID,
                text: text,
                planRequested: planRequested,
                attachments: attachments,
                now: now
            )
        } else {
            queueError = nil
            // The optimistic message is laid out at once so the native bottom
            // anchor pins it above the composer; the transcript presents that
            // as a glide. A reader in history is brought down to it.
            let browsing = !transcriptScrollPolicy.isFollowing
            transcriptScrollPolicy.resumeFollowing()
            streams.sendMessage(
                sessionID: sessionID,
                text: text,
                planRequested: planRequested,
                attachments: attachments
            )
            if browsing {
                transcriptScrollPolicy.scrollToBottom(
                    position: &transcriptScrollPosition,
                    reduceMotion: reduceMotion,
                    animation: .spring(response: 0.38, dampingFraction: 0.86)
                )
            }
        }
    }

    private func turnTransition(isOptimistic: Bool) -> AnyTransition {
        isOptimistic ? .sentMessage(reduceMotion: reduceMotion) : .identity
    }

    private func restoreArchivedThread() {
        guard connection.canWriteWorkspace, !restoringArchived else { return }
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

    /// What a plugin's view hears of the agent: desktop's `working` and
    /// `asking`, a question to the person open in the chat.
    private var pluginViewAgentState: ArtifactAgentState {
        let timeline = detail.flatMap { timelineEntryToDisplay(for: timelineRequest(for: $0)) }?.timeline
        if timeline?.blockingPermissionIDs.isEmpty == false {
            return .asking
        }
        return runPolicy.running ? .working : .idle
    }

    private func sendArtifactPrompt(_ text: String) {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty else { return }
        sendComposerMessage(trimmed, false, [])
    }

    private func sendContinueFromError() {
        sendComposerMessage("Continue", false, [])
    }

    private var fileMentionRoot: String? {
        guard !connection.isCloud else { return nil }
        if let cwd = session?.runtimeRef?.cwd?.trimmed, !cwd.isEmpty {
            return cwd
        }
        if let projectPath = session?.runtimeRef?.projectPath?.trimmed, !projectPath.isEmpty {
            return projectPath
        }
        return nil
    }

    @discardableResult
    private func applyQueueMutation(_ operation: () async -> String?) async -> String? {
        let context = queueContext
        let error = await operation()
        guard context == queueContext else { return error }
        queueError = error
        return error
    }

    private var findBar: some View {
        let matches = currentFindMatches
        let hasQuery = !FindQuery(findQuery).isEmpty
        let activeMatch = findSelection.index(in: matches).map { $0 + 1 } ?? 0
        let loadingHistory = hasQuery && sessionStore.loadingEarlierMessages.contains(sessionID)

        return HStack(spacing: 2) {
            Image(systemName: "magnifyingglass")
                .font(.jazSystem(21, weight: .regular))
                .foregroundStyle(JazTheme.ink)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            TextField("Find in thread", text: Binding(
                get: { findQuery },
                set: { value in
                    if FindQuery(value) != FindQuery(findQuery) { findSelection = ThreadFindSelection() }
                    findQuery = value
                }
            ))
                .font(.jazSystem(18))
                .foregroundStyle(JazTheme.ink)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($findFocused)
                .submitLabel(.search)
                .onSubmit {
                    findSelection.move(by: 1, in: matches)
                }
                .accessibilityLabel("Find in thread")
            Text(hasQuery ? "\(activeMatch)/\(matches.count)" : "")
                .font(.jazSystem(12, weight: .medium).monospacedDigit())
                .foregroundStyle(JazTheme.ink3)
                .frame(minWidth: 32, alignment: .trailing)
                .accessibilityIdentifier("thread-find-count")
            if loadingHistory {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Searching earlier messages")
            }
            Button {
                findSelection.move(by: -1, in: matches)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.jazSystem(15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(JazTheme.ink)
            .disabled(matches.isEmpty)
            .accessibilityLabel("Previous match")
            .keyboardShortcut(.upArrow, modifiers: .command)
            Button {
                findSelection.move(by: 1, in: matches)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.jazSystem(15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(JazTheme.ink)
            .disabled(matches.isEmpty)
            .accessibilityLabel("Next match")
            .keyboardShortcut(.downArrow, modifiers: .command)
            Button {
                closeFind()
            } label: {
                Image(systemName: "xmark")
                    .font(.jazSystem(15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(JazTheme.ink)
            .accessibilityLabel("Close thread search")
            .keyboardShortcut(.cancelAction)
        }
        .jazInputSurface()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .task {
            findFocused = true
        }
        .task(id: findHistorySessionID) {
            guard let id = findHistorySessionID else { return }
            while !Task.isCancelled, let cursor = sessionStore.details[id]?.historyCursor {
                await sessionStore.loadEarlierMessages(id: id)
                guard sessionStore.details[id]?.historyCursor != cursor else { return }
            }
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
    }

    private var findHistorySessionID: String? {
        guard connection.supportsPagination, !FindQuery(findQuery).isEmpty, detail != nil else { return nil }
        return sessionID
    }

    private func closeFind() {
        withAnimation(.easeOut(duration: 0.16)) {
            findOpen = false
        }
        findQuery = ""
        findSelection = ThreadFindSelection()
        findScroll.clear()
        findFocused = false
    }

    private var currentFindMatches: [FindMatch] {
        let query = FindQuery(findQuery)
        guard findOpen, !query.isEmpty, detail != nil else { return [] }
        guard let request = timelineRequest(for: detail),
              let entry = timelineEntryToDisplay(for: request)
        else { return [] }
        let users = request.signature.sentUsers
        let running = RunningTurn(turns: entry.timeline.turns + entry.missingSentTurns(for: users), policy: runPolicy)
        return transcriptFindMatches(in: entry, missing: entry.missingSentItems(for: users), query: query, runningTurnID: running?.id)
    }

    /// What the thread's body shows. Opening is one phase however it is
    /// reached, so the outline stays put from loading through preparation.
    private enum TranscriptPhase {
        case opening
        case failed(String)
        case ready(ThreadDetail, ChatTimelineRequest, ChatTimelineEntry)
        case empty
    }

    private var transcriptPhase: TranscriptPhase {
        if loading && detail == nil {
            return .opening
        }
        if let error = sessionStore.detailErrors[sessionID], detail == nil {
            return .failed(error)
        }
        guard let detail else {
            return .empty
        }
        guard let request = timelineRequest(for: detail),
              let entry = timelineEntryToDisplay(for: request)
        else {
            return .opening
        }
        return .ready(detail, request, entry)
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch transcriptPhase {
        case .opening:
            ThreadOpeningPlaceholder()
                .transition(.threadOpeningPlaceholder)
        case let .failed(error):
            ThreadLoadFailureView(reason: error) {
                await sessionStore.loadThread(id: sessionID, force: true)
            }
        case let .ready(detail, request, entry):
            transcript(detail, entry: entry, request: request)
                .id(sessionID)
                .transition(.threadTranscript)
        case .empty:
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func transcript(
        _ detail: ThreadDetail,
        entry: ChatTimelineEntry,
        request: ChatTimelineRequest
    ) -> some View {
        let grouped = groupTurns
        let separateTurns = grouped ? [] : sendingTurns
        let renderSeparateLiveTurn = !separateTurns.isEmpty
        let timeline = entry.timeline
        let findQuery = FindQuery(findQuery)
        let findActive = findOpen && !findQuery.isEmpty
        let historyCount = grouped ? timeline.turns.count : timeline.items.count
        let baselineVisibleHistory = grouped ? initialVisibleTurns : initialVisibleItems
        let historyBatchSize = grouped ? visibleTurnBatch : visibleItemBatch
        let replyJump = messageActions.jump
        let replyLocation = replyJump.flatMap {
            entry.replyLocation($0.anchor, grouped: grouped, activeTurnID: RunningTurn(turns: timeline.turns, policy: runPolicy)?.id)
        }
        let effectiveVisibleCount = min(
            historyCount,
            max(visibleHistoryCount, baselineVisibleHistory, replyLocation?.visibleCount ?? 0)
        )
        let historyStart = findActive ? 0 : max(0, historyCount - effectiveVisibleCount)
        let hiddenHistoryCount = historyStart
        let visibleItems = timeline.items.dropFirst(historyStart)
        let visibleTurns = timeline.turns.dropFirst(historyStart)
        // A sent message shows before the background timeline rebuild includes
        // it. It is the active turn, so the previous turn stays folded.
        let sentUsers = request.signature.sentUsers
        let missingTurns = grouped ? entry.missingSentTurns(for: sentUsers) : []
        let missingItems = grouped ? [] : entry.missingSentItems(for: sentUsers)
        let displayedTurns = Array(visibleTurns) + missingTurns
        let displayedItems = Array(visibleItems) + missingItems
        let insertedIDs = Set(missingTurns.map(\.id) + missingItems.map(\.id))
        let runningTurn = RunningTurn(turns: displayedTurns, policy: runPolicy)
        let missingUsers = missingTurns.compactMap(\.opener) + missingItems
        let findMatches = findActive
            ? transcriptFindMatches(in: entry, missing: missingUsers, query: findQuery, runningTurnID: runningTurn?.id)
            : []
        let activeFindMatch = findSelection.index(in: findMatches).map { findMatches[$0] }
        let find = ThreadFindResults(
            query: findQuery,
            rowIDs: Set(findMatches.map(\.id)),
            target: activeFindMatch.map { ThreadFindTarget(query: findQuery, match: $0, revision: findSelection.revision) }
        )
        let timelineEmpty = displayedItems.isEmpty && displayedTurns.isEmpty && timeline.anchored.isEmpty && !renderSeparateLiveTurn
        let livenessUpdatedAtDate = detail.sessionUpdated?.date ?? ISODate.parse(detail.session.updatedAt)
        let livenessLastActivityDate = ChatRunPolicy.lastActivity(sessionID: sessionID, detail: detail, streams: streams)?.date
        let storedError = detail.session.status == "error"
            ? detail.session.error?.trimmed.nilIfEmpty
                ?? detail.acpError?.trimmed.nilIfEmpty
                ?? "Unknown error."
            : nil
        // Desktop's visible error: the thread's own, else a failed reply's,
        // which a separately drawn live turn shows itself. A message the
        // server never took says so beside itself.
        let sessionError = storedError ?? (renderSeparateLiveTurn ? nil : liveTurn?.responseError?.trimmed.nilIfEmpty)
        let continueErrorAction = continueFromErrorAction(timeline: timeline)
        let timelineItemActions = TimelineItemActions(
            errorItemID: sessionError == nil ? trailingErrorItemID(in: timeline) : nil,
            errorAction: continueErrorAction
        )
        let liveTurnTools = renderSeparateLiveTurn ? liveTurn?.tools ?? [] : []
        let shownToolIDs = Set(liveTurnTools.map(\.id)).union(timeline.turns.last?.toolCallIDs ?? [])
        let arrivedToolIDs: Set<String> = runPolicy.showsCurrentWork && !findActive
            ? toolArrivals.arrived(shown: shownToolIDs, live: streams.liveToolIDs(for: sessionID), sessionID: sessionID)
            : []
        let flatGap = grouped ? CGFloat.zero : TranscriptRhythm.turnGap
        return ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                TranscriptScrollContainer(
                    position: $transcriptScrollPosition,
                    isNearBottom: $transcriptNearBottom,
                    sizeChangeAnchor: findOpen ? nil : transcriptScrollPolicy.sizeChangeAnchor,
                    preservesBottomOnResize: !findOpen,
                    leadingContentID: grouped ? displayedTurns.first?.id : visibleItems.first?.id,
                    onUserInteraction: { transcriptScrollPolicy.stopFollowing() },
                    onUserScrollSettled: { transcriptScrollPolicy.userScrollSettled(atBottom: $0 && !findActive) },
                    onTap: dismissKeyboard
                ) {
                    TranscriptHistoryStack(
                        lazy: grouped
                            ? (findActive ? historyCount : effectiveVisibleCount) > initialVisibleTurns
                            : displayedItems.count > initialVisibleItems,
                        spacing: grouped ? TranscriptRhythm.turnGap : 0
                    ) {
                        if timelineEmpty && !runPolicy.showsCurrentWork {
                            EmptyThreadView()
                        }

                        if connection.supportsPagination && detail.hasEarlier && hiddenHistoryCount == 0 {
                            Button {
                                transcriptScrollPolicy.stopFollowing()
                                historyPrependAnchor = firstVisibleHistoryAnchorID(
                                    grouped: grouped,
                                    visibleTurns: visibleTurns,
                                    visibleItems: visibleItems
                                )
                                Task {
                                    await sessionStore.loadEarlierMessages(id: sessionID)
                                    if sessionStore.historyErrors[sessionID] != nil ||
                                        sessionStore.details[sessionID]?.historyCursor == detail.historyCursor {
                                        historyPrependAnchor = nil
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.up")
                                    Text("Load earlier messages")
                                }
                                .liveShimmer(active: sessionStore.loadingEarlierMessages.contains(sessionID))
                                .font(JazFont.ui(13, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(JazTheme.ink2)
                            .disabled(sessionStore.loadingEarlierMessages.contains(sessionID))
                            .padding(.bottom, flatGap)
                        }

                        if let historyError = sessionStore.historyErrors[sessionID] {
                            ErrorNotice(message: historyError)
                                .padding(.bottom, flatGap)
                        }

                        EarlierHistoryButton(
                            hiddenCount: hiddenHistoryCount,
                            unit: grouped ? "turns" : "history items"
                        ) {
                            transcriptScrollPolicy.stopFollowing()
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
                        .padding(.bottom, hiddenHistoryCount > 0 ? flatGap : 0)

                        if grouped {
                            ForEach(displayedTurns) { turn in
                                turnView(
                                    turn,
                                    entry: entry,
                                    timeline: timeline,
                                    running: runningTurn,
                                    findActive: findActive,
                                    find: find,
                                    itemActions: timelineItemActions,
                                    replySectionLimit: replyLocation?.turnID == turn.id ? replyLocation?.sectionLimit : nil
                                )
                                .id(turn.id)
                                .transition(turnTransition(isOptimistic: insertedIDs.contains(turn.id)))
                            }
                        } else {
                            let items = displayedItems
                            let gaps = TranscriptRhythm.flatGaps(for: items)
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                timelineView(
                                    item,
                                    timeline: timeline,
                                    active: runPolicy.running && item.id == timeline.items.last?.id,
                                    find: find,
                                    itemActions: timelineItemActions
                                )
                                .padding(.top, gaps[index])
                                .id(item.id)
                                .transition(turnTransition(isOptimistic: insertedIDs.contains(item.id)))
                            }
                        }

                        if renderSeparateLiveTurn {
                            ForEach(separateTurns, id: \.sendID) { turn in
                                let assistantFindID = liveAssistantFindID(turn)
                                LiveTurnView(
                                    live: turn,
                                    assistantFindHighlight: find.highlight(for: assistantFindID),
                                    onOpenFileReference: openFileReference,
                                    onOpenWebURL: openPreviewURL,
                                    onArtifactPrompt: sendArtifactPrompt
                                )
                                .padding(.top, flatGap)
                                .id(assistantFindID)
                            }
                        } else if grouped {
                            if let steer = detail.session.pendingSteerMessage {
                                PendingSteerBubble(prompt: steer)
                                    .transition(.pendingSteer(reduceMotion: reduceMotion))
                            }
                            if runPolicy.running {
                                SessionLivenessIndicator(
                                    agent: detail.session.runtimeRef?.agent ?? detail.session.runtime,
                                    starting: agentStarting,
                                    thinking: timeline.isThinking,
                                    compacting: timeline.isCompacting || detail.compacting,
                                    retrying: timeline.retrying,
                                    updatedAtDate: livenessUpdatedAtDate,
                                    lastActivityDate: livenessLastActivityDate
                                )
                                .padding(.top, displayedTurns.isEmpty ? 0 : TranscriptRhythm.statusLineInset)
                                .glidesBelowGrowingContent()
                                .transition(.liveStatus(reduceMotion: reduceMotion))
                            }
                        }

                        if !timeline.anchored.isEmpty {
                            ForEach(timeline.anchored) { item in
                                timelineView(
                                    item,
                                    timeline: timeline,
                                    find: find,
                                    itemActions: timelineItemActions
                                )
                                    .padding(.top, flatGap)
                                    .id(item.id)
                            }
                        }

                        if let error = sessionError {
                            ErrorNotice(
                                message: error,
                                context: storedError == nil ? nil : sessionErrorContext(detail.session),
                                action: continueErrorAction
                            )
                            .padding(.top, flatGap)
                        }
                    }
                    .scrollTargetLayout()
                    .environment(\.threadFindScroll, findScroll)
                    .transcriptColumn()
                    .marksArrivals()
                    .environment(\.transcriptSessionID, sessionID)
                    .environment(\.sentMessageDeliveries, request.deliveries)
                    .environment(\.sentMessageChat, .thread(sessionID))
                    .environment(\.transcriptImageRefreshGeneration, imageRefreshGeneration)
                    .environment(\.arrivedToolIDs, arrivedToolIDs)
                    .onChange(of: shownToolIDs, initial: true) { _, shown in
                        toolArrivals.commit(shown: shown, sessionID: sessionID)
                    }
                }

                TranscriptScrollToBottomButton(visible: !transcriptNearBottom && !findActive) {
                    transcriptScrollPolicy.scrollToBottom(
                        position: &transcriptScrollPosition,
                        reduceMotion: reduceMotion
                    )
                }
            }
            .shimmerRefreshable {
                TranscriptImageStore.shared.forgetSessionFiles(sessionID: sessionID)
                imageRefreshGeneration += 1
                await sessionStore.loadThread(id: sessionID, force: true)
            }
            .onAppear {
                visibleHistoryCount = effectiveVisibleCount
            }
            .onChange(of: grouped) { _, isGrouped in
                visibleHistoryCount = isGrouped ? initialVisibleTurns : initialVisibleItems
            }
            .onChange(of: historyCount) { oldCount, nextCount in
                if nextCount > oldCount && (historyPrependAnchor != nil || (!transcriptScrollPolicy.isFollowing && !findActive)) {
                    visibleHistoryCount = min(nextCount, visibleHistoryCount + (nextCount - oldCount))
                } else {
                    visibleHistoryCount = min(nextCount, max(visibleHistoryCount, baselineVisibleHistory))
                }
                if let anchorID = historyPrependAnchor, !sessionStore.loadingEarlierMessages.contains(sessionID) {
                    historyPrependAnchor = nil
                    DispatchQueue.main.async {
                        proxy.scrollTo(anchorID, anchor: .top)
                    }
                }
            }
            .task(id: find.target) {
                guard !Task.isCancelled else { return }
                findSelection.retain(activeFindMatch)
                guard let target = find.target else {
                    findScroll.clear()
                    return
                }
                transcriptScrollPolicy.stopFollowing()
                let rowID = target.match.id
                let turnIndex = grouped ? displayedTurns.firstIndex {
                    $0.opener?.id == rowID || $0.items.contains { $0.id == rowID }
                } : nil
                let rowIndex = grouped ? turnIndex : displayedItems.firstIndex { $0.id == rowID }
                if let rowIndex {
                    visibleHistoryCount = max(visibleHistoryCount, historyCount - rowIndex)
                }
                let mountID = turnIndex.map { displayedTurns[$0].id } ?? rowID
                let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.2)
                findScroll.select(target, animated: !reduceMotion) { mounted in
                    withAnimation(animation, completionCriteria: .removed) {
                        proxy.scrollTo(mountID, anchor: .center)
                    } completion: {
                        mounted()
                    }
                }
            }
            .task(id: replyLocation.map { $0.itemID + (replyJump?.id.uuidString ?? "") }) {
                guard let replyLocation, let replyJump else { return }
                visibleHistoryCount = max(visibleHistoryCount, replyLocation.visibleCount)
                if let turnID = replyLocation.turnID, let limit = replyLocation.sectionLimit {
                    turnSectionLimits[turnID] = max(turnSectionLimits[turnID] ?? initialVisibleSectionsPerTurn, limit)
                }
                await Task.yield()
                guard !Task.isCancelled, messageActions.jump == replyJump else { return }
                transcriptNearBottom = false
                transcriptScrollPolicy.stopFollowing()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo(replyLocation.itemID, anchor: .center)
                }
                messageActions.finishJump(replyJump)
            }
        }
    }

    private func timelineRequest(for detail: ThreadDetail?) -> ChatTimelineRequest? {
        guard let detail else { return nil }
        let includeLiveEvents = preparedTimelineEntry?.signature.sessionID == sessionID && runPolicy.showsCurrentWork
        let liveEvents = includeLiveEvents ? streams.events(for: sessionID) : []
        let initial = sessionStore.initialTurn(for: sessionID).map { [$0] } ?? []
        let liveInput = LiveTurnReconciler.reconcile(
            messages: detail.messages,
            sends: initial + streams.trackedSends(for: sessionID),
            sentIdentities: streams.sentIdentities(for: sessionID)
        )
        let signature = ChatTimelineSignature(
            sessionID: sessionID,
            detailRevision: detailRevision,
            liveEventRevision: includeLiveEvents ? streams.liveEventRevision(for: sessionID) : 0,
            sentUsers: liveInput.sentUsers
        )
        return ChatTimelineRequest(
            signature: signature,
            messages: liveInput.messages,
            detail: detail,
            liveEvents: liveEvents,
            sessionID: sessionID,
            deliveries: liveInput.deliveries
        )
    }

    /// The background-built entry for this thread, or, before the first one is
    /// ready, a cached entry from `SessionStore` or a thread small enough to
    /// build within a frame.
    private func timelineEntryToDisplay(for request: ChatTimelineRequest?) -> ChatTimelineEntry? {
        guard let request else { return nil }
        if let entry = preparedEntry(for: request) {
            return entry
        }
        if let cached = sessionStore.preparedTimeline(for: request.sessionID, matching: request.signature) {
            return cached
        }
        guard request.messages.count + request.detail.events.count + request.liveEvents.count <= immediateTimelineItemLimit else {
            return nil
        }
        return ChatTimelineCache.buildEntry(
            messages: request.messages,
            detail: request.detail,
            liveEvents: request.liveEvents,
            sessionID: request.sessionID,
            signature: request.signature
        )
    }

    private func preparedEntry(for request: ChatTimelineRequest) -> ChatTimelineEntry? {
        guard let entry = preparedTimelineEntry, entry.signature.sessionID == request.sessionID else { return nil }
        return entry
    }

    private func prepareTimelineForCurrentState() async {
        guard let request = timelineRequest(for: detail) else {
            preparedTimelineEntry = nil
            return
        }
        guard preparedTimelineEntry?.signature != request.signature else { return }
        if let cached = sessionStore.preparedTimeline(for: request.sessionID, matching: request.signature) {
            preparedTimelineEntry = cached
            timelineCache.recordRefresh()
            return
        }
        let backgroundRefresh = preparedEntry(for: request) != nil
        if backgroundRefresh {
            do {
                try await Task.sleep(for: timelineCache.refreshDelay())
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

        // A rebuild overtaken by newer changes while it ran still shows a later
        // state than the one on screen; the newer rebuild follows it.
        let latest = timelineTaskKey
        let current = !Task.isCancelled && latest == request.signature
        let advancesHistory = latest?.sentUsers == entry.signature.sentUsers &&
            preparedTimelineEntry.map { entry.signature.supersedes($0.signature) } == true
        guard current || advancesHistory else {
            return
        }

        preparedTimelineEntry = entry
        sessionStore.rememberPreparedTimeline(entry, for: request.sessionID)
        timelineCache.recordRefresh()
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

    private func transcriptFindMatches(
        in entry: ChatTimelineEntry,
        missing: [TimelineItem],
        query: FindQuery,
        runningTurnID: String?
    ) -> [FindMatch] {
        let stored = timelineCache.findMatches(entry: entry, query: query, groupTurns: groupTurns, runningTurnID: runningTurnID)
        let sent = missing.flatMap { item in
            let content = TranscriptFindContent(item: item, timeline: entry.timeline, sessionID: sessionID)
            return ChatTimelineCache.findMatches(id: item.id, content: content, query: query)
        }
        let live = groupTurns ? [] : sendingTurns.flatMap { turn in
            ChatTimelineCache.findMatches(id: liveAssistantFindID(turn), content: TranscriptFindContent(live: turn), query: query)
        }
        return stored.history + sent + live + stored.anchored
    }

    private func dismissKeyboard() {
        findFocused = false
#if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
#endif
    }

    private func consumePendingMessageFocus() {
        guard let request = navigation.takePendingMessageFocus(for: sessionID) else { return }
        messageActions.jump = .init(id: request.token, anchor: MessageAddress.savedAnchor(request.seq))
    }

    @ViewBuilder
    private func timelineView(
        _ item: TimelineItem,
        timeline: TimelineBuild,
        active: Bool = false,
        find: ThreadFindResults,
        itemActions: TimelineItemActions = .none
    ) -> some View {
        switch item {
        case let .message(message):
            MessageBubble(
                message: message,
                sessionID: sessionID,
                findHighlight: find.highlight(for: item.id),
                onOpenFileReference: openFileReference,
                onOpenWebURL: openPreviewURL,
                onArtifactPrompt: sendArtifactPrompt
            )
            .modifier(FindMatchHighlight(state: find.state(for: item.id)))
        case .event, .tools, .app, .compaction:
            EventRow(
                item: item,
                timeline: timeline,
                currentSessionID: sessionID,
                active: active,
                findHighlight: find.highlight(for: item.id),
                onOpenSession: { navigation.selectSession($0) },
                onOpenFileReference: openFileReference,
                onOpenWebURL: openPreviewURL,
                onArtifactPrompt: sendArtifactPrompt,
                errorAction: itemActions.errorAction(for: item.id)
            )
            .modifier(FindMatchHighlight(state: find.state(for: item.id)))
        }
    }

    @ViewBuilder
    private func turnView(
        _ turn: TimelineTurn,
        entry: ChatTimelineEntry,
        timeline: TimelineBuild,
        running: RunningTurn?,
        findActive: Bool,
        find: ThreadFindResults,
        itemActions: TimelineItemActions,
        replySectionLimit: Int? = nil
    ) -> some View {
        let containsTarget = find.target.map { target in
            turn.opener?.id == target.match.id || turn.items.contains { $0.id == target.match.id }
        } ?? false
        let allSections = entry.sections(for: turn, active: turn.id == running?.id)
        let visibleLimit = max(
            turnSectionLimit(for: turn, sectionCount: allSections.count, findActive: findActive),
            replySectionLimit ?? 0
        )
        let hiddenSectionCount = max(0, allSections.count - visibleLimit)
        let sections = Array(allSections.dropFirst(hiddenSectionCount))
        let gaps = TranscriptRhythm.gaps(for: sections)
        TranscriptHistoryStack(lazy: sections.count > initialVisibleSectionsPerTurn && !containsTarget, spacing: 0) {
            if hiddenSectionCount > 0 {
                EarlierHistoryButton(hiddenCount: hiddenSectionCount, unit: "events in this turn") {
                    revealMoreSections(in: turn, sectionCount: allSections.count, currentLimit: visibleLimit)
                }
                .padding(.bottom, TranscriptRhythm.blockGap)
            }

            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                Group {
                    switch section {
                    case let .item(item):
                        timelineView(
                            item,
                            timeline: timeline,
                            active: item.id == running?.liveRowID,
                            find: find,
                            itemActions: itemActions
                        )
                            .id(item.id)
                    case let .work(items, duration, _):
                        WorkSectionView(
                            items: items,
                            duration: duration,
                            timeline: timeline,
                            currentSessionID: sessionID,
                            find: find,
                            onOpenSession: { navigation.selectSession($0) },
                            onOpenFileReference: openFileReference,
                            onOpenWebURL: openPreviewURL,
                            onArtifactPrompt: sendArtifactPrompt,
                            itemActions: itemActions
                        )
                        .id(section.id)
                    }
                }
                .padding(.top, gaps[index])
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

    private func openFileReference(_ reference: FileReference) {
        contentDestination = .file(reference)
    }

    private func openPreviewURL(_ url: URL) {
        if let deepLink = JazDeepLink.parse(url) {
            navigation.open(deepLink)
            return
        }
        contentDestination = .preview(url)
    }

    private func sessionErrorContext(_ session: JazSession) -> String? {
        let parts = [session.modelProvider, session.model]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
        let context = parts.joined(separator: " · ")
        return context.isEmpty ? nil : context
    }

    private func continueFromErrorAction(timeline: TimelineBuild) -> ErrorNoticeAction? {
        guard !isArchived,
              runPolicy.allowsErrorRecovery,
              timeline.blockingPermissionIDs.isEmpty
        else { return nil }
        return ErrorNoticeAction(
            label: "Continue",
            icon: .play,
            accessibilityHint: "Continues this thread after the error",
            action: sendContinueFromError
        )
    }

    private func trailingErrorItemID(in timeline: TimelineBuild) -> String? {
        guard let item = (timeline.anchored.isEmpty ? timeline.items : timeline.anchored).last,
              case let .event(event, _) = item,
              event.acp?.error?.trimmed.isEmpty == false
        else { return nil }
        return item.id
    }

}
