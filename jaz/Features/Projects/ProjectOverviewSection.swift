import SwiftUI

/// Native SwiftUI Project Overview dashboard rendered inside `ProjectDetailView`.
/// Displays status counts, Coordinator bot binding, sandboxed
/// Live Status Canvas, nested `parent -> child` live threads with worker/todo
/// progress, project routines, and project artifacts.
struct ProjectOverviewSection: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(BotStore.self) private var botStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore

    let project: JazProject
    let overview: ProjectOverview?
    let isLoading: Bool
    let isLive: Bool
    let errorMessage: String?
    let onRetry: () -> Void

    @State private var showCoordinatorPicker = false
    @State private var busyAction = false
    @State private var busyRoutineIDs: Set<String> = []
    @State private var showAllThreads = false

    private var canManage: Bool {
        projectStore.canManage(project)
    }

    private var canContribute: Bool {
        connection.canWriteWorkspace && project.canContribute && !project.archived
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let overview {
                if let canvas = overview.statusCanvas, canvas.hasRenderableHTML {
                    ProjectStatusCanvasCard(canvas: canvas, isLive: isLive)
                }

                threadsSection(overview.threads, counts: overview.counts)

                if overview.coordinator != nil || (canManage && !project.archived) {
                    coordinatorSection(overview)
                }

                let resolvedRepos = !overview.project.effectiveRepos.isEmpty
                    ? overview.project.effectiveRepos
                    : project.effectiveRepos
                let resolvedLocalFolders = !overview.project.effectiveLocalFolders.isEmpty
                    ? overview.project.effectiveLocalFolders
                    : project.effectiveLocalFolders
                if !resolvedRepos.isEmpty || !resolvedLocalFolders.isEmpty {
                    ProjectResourcesCard(
                        repos: resolvedRepos,
                        localFolders: resolvedLocalFolders
                    )
                }

                if !overview.routines.isEmpty {
                    routinesSection(overview.routines)
                }

                if !overview.artifacts.isEmpty {
                    artifactsSection(overview.artifacts)
                }
            } else if isLoading {
                SkeletonRows(count: 5)
                    .padding(12)
                    .background(cardBackground)
            } else if let errorMessage {
                VStack(spacing: 10) {
                    Text(errorMessage)
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink2)
                        .multilineTextAlignment(.center)
                    Button("Retry", action: onRetry)
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .background(cardBackground)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.3.group")
                        .font(.jazSystem(22, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                    Text("No overview data yet")
                        .font(JazFont.ui(14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(cardBackground)
            }
        }
        .sheet(isPresented: $showCoordinatorPicker) {
            CoordinatorBotPickerSheet(
                selectedBotID: project.coordinatorBotID,
                bots: botStore.coordinatorCandidates,
                onRefresh: { await botStore.refresh() },
                onSelect: { botID in
                    Task { await updateCoordinator(botID: botID) }
                }
            )
        }
    }

    private func activitySummary(_ counts: ProjectOverviewCounts) -> String {
        var parts: [String] = []
        if counts.needsAttention > 0 {
            parts.append(counts.needsAttention == 1 ? "1 needs attention" : "\(counts.needsAttention) need attention")
        }
        if counts.readyForReview > 0 { parts.append("\(counts.readyForReview) ready for review") }
        if counts.workingThreads > 0 { parts.append("\(counts.workingThreads) working") }
        if counts.totalThreads > 0 { parts.append(counts.totalThreads == 1 ? "1 chat" : "\(counts.totalThreads) chats") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Coordinator

    @ViewBuilder
    private func coordinatorSection(_ overview: ProjectOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Coordinator")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                if canManage && !project.archived {
                    Button {
                        showCoordinatorPicker = true
                    } label: {
                        Text(overview.coordinator == nil ? "Choose bot" : "Change")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(JazTheme.primary)
                            .frame(minHeight: 44)
                    }
                    .disabled(busyAction)
                }
            }

            if let coordinator = overview.coordinator {
                Button {
                    navigation.showBot(coordinator.botID)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            BotFace(
                                avatar: coordinator.avatar ?? .defaultCloud,
                                size: 34,
                                mood: coordinator.thinking ? .thinking : (coordinator.isWorking ? .working : .idle),
                                live: coordinator.isWorking
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(coordinator.name)
                                        .font(JazFont.ui(15, weight: .semibold))
                                        .foregroundStyle(JazTheme.ink)
                                        .lineLimit(1)
                                    if coordinator.isWorking {
                                        ProgressView()
                                            .controlSize(.mini)
                                    } else if coordinator.unread {
                                        Circle()
                                            .fill(JazTheme.primary)
                                            .frame(width: 7, height: 7)
                                    }
                                }
                                let subtitle = [coordinator.model, coordinator.worker?.summaryLine ?? coordinator.preview]
                                    .compactMap { $0?.trimmed.nilIfEmpty }
                                    .joined(separator: " · ")
                                if !subtitle.isEmpty {
                                    Text(subtitle)
                                        .font(JazFont.ui(12))
                                        .foregroundStyle(JazTheme.ink2)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(JazTheme.ink3)
                        }

                        if coordinator.todo.hasProgress {
                            ProjectTodoProgressView(todo: coordinator.todo)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Live Nested Threads

    @ViewBuilder
    private func threadsSection(_ threads: [ProjectOverviewThread], counts: ProjectOverviewCounts) -> some View {
        let visible = threads.prefix(showAllThreads ? threads.count : 4)
        let summary = activitySummary(counts)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Activity")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if isLive {
                    Label("Live", systemImage: "waveform")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(JazTheme.ok)
                }
            }
            if !summary.isEmpty {
                Text(summary).font(.footnote).monospacedDigit().foregroundStyle(JazTheme.ink2)
            }

            if threads.isEmpty {
                Text("No active tasks or chats yet.")
                    .font(.subheadline)
                    .foregroundStyle(JazTheme.ink2)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, thread in
                        if index > 0 {
                            Divider()
                                .overlay(JazTheme.border)
                                .padding(.leading, 14)
                        }
                        ProjectOverviewThreadTreeRow(thread: thread, depth: 0) { selectedID in
                            navigation.selectSession(selectedID)
                        }
                    }
                }
                .padding(.horizontal, -14)
                if threads.count > 4 {
                    Button(showAllThreads ? "Show less" : "Show all \(threads.count)") {
                        showAllThreads.toggle()
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                }
            }
        }
    }

    // MARK: - Project Routines

    @ViewBuilder
    private func routinesSection(_ routines: [ProjectOverviewRoutine]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Routines")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let counts = overview?.counts {
                Text("\(counts.activeRoutines) active").font(.footnote).foregroundStyle(JazTheme.ink2)
            }

            VStack(spacing: 0) {
                ForEach(Array(routines.enumerated()), id: \.element.id) { index, routine in
                    if index > 0 {
                        Divider()
                            .overlay(JazTheme.border)
                            .padding(.leading, 14)
                    }
                    routineRow(routine)
                }
            }
            .background(cardBackground)
        }
    }

    private func routineRow(_ routine: ProjectOverviewRoutine) -> some View {
        HStack(spacing: 10) {
            Image(systemName: routine.running ? "arrow.triangle.2.circlepath" : (routine.isEffectivelyPaused ? "pause.circle" : "clock"))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(routine.running ? JazTheme.primary : (routine.isEffectivelyPaused ? JazTheme.ink3 : JazTheme.ink2))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(routine.name)
                        .font(JazFont.ui(14, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                    if routine.running {
                        Text("Running")
                            .font(JazFont.ui(11, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                    } else if routine.isEffectivelyPaused {
                        Text("Paused")
                            .font(JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }
                Text(routine.timingDescription)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if canContribute {
                if busyRoutineIDs.contains(routine.id) {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Menu {
                        Button {
                            Task { await runRoutine(routine) }
                        } label: {
                            Label("Run now", systemImage: "play")
                        }
                        if canManage {
                            Button {
                                Task { await toggleRoutinePause(routine) }
                            } label: {
                                Label(
                                    routine.isOwnPaused ? "Resume routine" : "Pause routine",
                                    systemImage: routine.isOwnPaused ? "play.circle" : "pause.circle"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 17))
                            .foregroundStyle(JazTheme.ink2)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Actions for \(routine.name)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Project Artifacts

    @ViewBuilder
    private func artifactsSection(_ artifacts: [ProjectOverviewArtifact]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Artifacts")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(artifacts.enumerated()), id: \.element.id) { index, artifact in
                    if index > 0 {
                        Divider()
                            .overlay(JazTheme.border)
                            .padding(.leading, 14)
                    }
                    Button {
                        openArtifact(artifact)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: artifact.systemImage)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(JazTheme.primary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(artifact.title)
                                    .font(JazFont.ui(14, weight: .medium))
                                    .foregroundStyle(JazTheme.ink)
                                    .lineLimit(1)
                                let meta = [
                                    artifact.kindLabel,
                                    artifact.description?.trimmed.nilIfEmpty ?? artifact.path?.trimmed.nilIfEmpty,
                                    artifact.version.map { "v\($0)" },
                                ]
                                .compactMap { $0 }
                                .joined(separator: " · ")
                                if !meta.isEmpty {
                                    Text(meta)
                                        .font(JazFont.ui(12))
                                        .foregroundStyle(JazTheme.ink3)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 4)

                            if artifact.appID != nil || artifact.threadID != nil {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(JazTheme.ink3)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(cardBackground)
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(JazTheme.surface)
    }

    // MARK: - Actions

    private func updateCoordinator(botID: String?) async {
        busyAction = true
        defer { busyAction = false }
        do {
            _ = try await projectStore.setCoordinatorBot(id: project.id, botID: botID)
            toastStore.show(botID == nil ? "Unbound coordinator bot" : "Updated coordinator bot")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func runRoutine(_ routine: ProjectOverviewRoutine) async {
        busyRoutineIDs.insert(routine.id)
        defer { busyRoutineIDs.remove(routine.id) }
        do {
            try await projectStore.runProjectRoutine(id: routine.id, projectID: project.id)
            toastStore.show("Started \(routine.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func toggleRoutinePause(_ routine: ProjectOverviewRoutine) async {
        busyRoutineIDs.insert(routine.id)
        defer { busyRoutineIDs.remove(routine.id) }
        do {
            let nextPaused = !routine.isOwnPaused
            try await projectStore.setProjectRoutineStatus(id: routine.id, paused: nextPaused, projectID: project.id)
            toastStore.show(nextPaused ? "Paused \(routine.name)" : "Resumed \(routine.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

    private func openArtifact(_ artifact: ProjectOverviewArtifact) {
        if artifact.kind == "app", let appID = artifact.appID?.trimmed.nilIfEmpty {
            navigation.showPublishedApp(appID)
            return
        }
        if let threadID = artifact.threadID?.trimmed.nilIfEmpty {
            navigation.selectSession(threadID)
        }
    }
}

private struct CoordinatorBotPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let selectedBotID: String?
    let bots: [Bot]
    let onRefresh: () async -> Void
    let onSelect: (String?) -> Void

    var body: some View {
        NavigationStack {
            List {
                Button {
                    onSelect(nil)
                    dismiss()
                } label: {
                    HStack {
                        Text("None")
                            .font(JazFont.ui(15))
                            .foregroundStyle(JazTheme.ink)
                        Spacer()
                        if selectedBotID == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(JazTheme.primary)
                        }
                    }
                }
                .listRowBackground(JazTheme.surface)

                if bots.isEmpty {
                    Text("No bots available in this workspace yet.")
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink3)
                        .listRowBackground(JazTheme.surface)
                } else {
                    ForEach(bots) { bot in
                        Button {
                            onSelect(bot.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                BotFace(avatar: bot.avatar, size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bot.name)
                                        .font(JazFont.ui(15, weight: .medium))
                                        .foregroundStyle(JazTheme.ink)
                                    if let model = bot.model?.trimmed.nilIfEmpty {
                                        Text(model)
                                            .font(JazFont.ui(12))
                                            .foregroundStyle(JazTheme.ink3)
                                    }
                                }
                                Spacer()
                                if selectedBotID == bot.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(JazTheme.primary)
                                }
                            }
                        }
                        .listRowBackground(JazTheme.surface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(JazTheme.bg)
            .navigationTitle("Coordinator Bot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                if bots.isEmpty {
                    await onRefresh()
                }
            }
        }
    }
}
