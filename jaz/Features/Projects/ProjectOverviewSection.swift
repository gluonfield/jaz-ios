import SwiftUI

/// Native SwiftUI Project Overview dashboard rendered inside `ProjectDetailView`.
/// Displays status counts, Coordinator bot binding & pause control, sandboxed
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

    private var canManage: Bool {
        projectStore.canManage(project)
    }

    private var canContribute: Bool {
        connection.canWriteWorkspace && project.canContribute && !project.archived
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let overview {
                countsStrip(overview.counts)

                coordinatorAndControlCard(overview)

                if let canvas = overview.statusCanvas, canvas.hasRenderableHTML {
                    ProjectStatusCanvasCard(canvas: canvas, isLive: isLive)
                }

                threadsSection(overview.threads)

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
                bots: botStore.bots.filter { !$0.isGroup },
                onRefresh: { await botStore.refresh() },
                onSelect: { botID in
                    Task { await updateCoordinator(botID: botID) }
                }
            )
        }
    }

    // MARK: - Counts Strip

    @ViewBuilder
    private func countsStrip(_ counts: ProjectOverviewCounts) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                countPill(
                    value: counts.workingThreads,
                    label: "Working",
                    tint: counts.workingThreads > 0 ? JazTheme.primary : JazTheme.ink3
                )
                if counts.needsAttention > 0 {
                    countPill(value: counts.needsAttention, label: "Attention", tint: JazTheme.danger)
                }
                if counts.readyForReview > 0 {
                    countPill(value: counts.readyForReview, label: "Review", tint: .green)
                }
                countPill(value: counts.totalThreads, label: "Chats", tint: JazTheme.ink2)
                if counts.routines > 0 {
                    countPill(value: counts.activeRoutines, label: "Active routines", tint: JazTheme.ink2)
                }
                if counts.artifacts > 0 {
                    countPill(value: counts.artifacts, label: "Artifacts", tint: JazTheme.ink2)
                }
            }
        }
    }

    private func countPill(value: Int, label: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Text("\(value)")
                .font(JazFont.ui(13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(JazFont.ui(12, weight: .medium))
                .foregroundStyle(JazTheme.ink2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(JazTheme.surface))
        .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 1))
    }

    // MARK: - Coordinator & Pause Card

    @ViewBuilder
    private func coordinatorAndControlCard(_ overview: ProjectOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Coordinator")
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
                    .textCase(.uppercase)

                Spacer(minLength: 4)

                if canManage && !project.archived {
                    Button {
                        showCoordinatorPicker = true
                    } label: {
                        Text(overview.coordinator == nil ? "Bind bot" : "Change")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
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
            } else {
                Text(canManage
                     ? "No coordinator bot bound yet. Bind a bot to orchestrate chats and update the live status canvas."
                     : "No coordinator bot bound to this project.")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
            }

            if canManage && !project.archived {
                Divider()
                    .overlay(JazTheme.border)
                Toggle(isOn: Binding(
                    get: { overview.project.paused },
                    set: { nextValue in
                        Task { await togglePaused(nextValue) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pause project")
                            .font(JazFont.ui(14, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                        Text(overview.project.paused
                             ? "Project routines are paused until resumed."
                             : "Pauses scheduled project routines without archiving.")
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }
                .toggleStyle(.systemGreen)
                .disabled(busyAction)
            } else if overview.project.paused {
                Divider()
                    .overlay(JazTheme.border)
                Label("Project automation is paused", systemImage: "pause.circle")
                    .font(JazFont.ui(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink2)
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    // MARK: - Live Nested Threads

    @ViewBuilder
    private func threadsSection(_ threads: [ProjectOverviewThread]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Live Tasks & Chats")
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink2)
                Spacer()
                if isLive {
                    Text("Live")
                        .font(JazFont.ui(11, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                }
            }

            if threads.isEmpty {
                Text("No active tasks or chats in this project yet.")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(cardBackground)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(threads.enumerated()), id: \.element.id) { index, thread in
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
                .background(cardBackground)
            }
        }
    }

    // MARK: - Project Routines

    @ViewBuilder
    private func routinesSection(_ routines: [ProjectOverviewRoutine]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Routines")
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(JazTheme.ink2)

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
                            .frame(width: 32, height: 32)
                    }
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
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(JazTheme.ink2)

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
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(JazTheme.border, lineWidth: 1)
            )
    }

    // MARK: - Actions

    private func togglePaused(_ paused: Bool) async {
        busyAction = true
        defer { busyAction = false }
        do {
            _ = try await projectStore.setPaused(id: project.id, paused: paused)
            toastStore.show(paused ? "Paused \(project.name)" : "Resumed \(project.name)")
        } catch {
            toastStore.show(error.localizedDescription, style: .danger)
        }
    }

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

/// Recursive `parent -> child` thread row displaying state badge, worker progress,
/// todo progress bar/items, PR/branch pill, and child tally.
private struct ProjectOverviewThreadTreeRow: View {
    let thread: ProjectOverviewThread
    let depth: Int
    let onSelect: (String) -> Void

    @State private var showAllTodos = false

    private var indent: CGFloat {
        CGFloat(min(depth, 4)) * 18
    }

    private var stateTint: Color {
        switch thread.stateKind {
        case .working:
            JazTheme.primary
        case .needsAttention:
            JazTheme.danger
        case .readyForReview:
            .green
        case .resolved:
            JazTheme.ink3
        case .idle:
            JazTheme.ink2
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                onSelect(thread.id)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    if depth > 0 {
                        Rectangle()
                            .fill(JazTheme.border)
                            .frame(width: 2)
                            .padding(.vertical, 2)
                    }

                    Circle()
                        .fill(stateTint)
                        .frame(width: 8, height: 8)
                        .padding(.top, 6)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(thread.displayTitle)
                                .font(JazFont.ui(14, weight: depth == 0 ? .semibold : .medium))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)

                            if thread.unread {
                                Circle()
                                    .fill(JazTheme.primary)
                                    .frame(width: 6, height: 6)
                            }

                            Spacer(minLength: 4)

                            Text(thread.stateKind.label)
                                .font(JazFont.ui(11, weight: .medium))
                                .foregroundStyle(stateTint)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(stateTint.opacity(0.12)))
                        }

                        if let workerLine = thread.worker?.summaryLine {
                            HStack(spacing: 6) {
                                if thread.worker?.isWorking == true {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(workerLine)
                                    .font(JazFont.ui(12))
                                    .foregroundStyle(JazTheme.ink2)
                                    .lineLimit(1)
                            }
                        }

                        if thread.todo.hasProgress {
                            ProjectTodoProgressView(todo: thread.todo, expanded: $showAllTodos)
                        }

                        metadataLine
                    }
                }
                .padding(.leading, 14 + indent)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !thread.children.isEmpty {
                ForEach(thread.children) { child in
                    Divider()
                        .overlay(JazTheme.border.opacity(0.6))
                        .padding(.leading, 14 + indent + 18)
                    ProjectOverviewThreadTreeRow(thread: child, depth: depth + 1, onSelect: onSelect)
                }
            }
        }
    }

    @ViewBuilder
    private var metadataLine: some View {
        let parts: [String] = {
            var list: [String] = []
            if let branch = thread.gitBranch?.trimmed.nilIfEmpty {
                list.append(branch)
            }
            if let pr = thread.gitPRNumber, pr > 0 {
                list.append("PR #\(pr)")
            }
            if let tally = thread.childTally, tally.total > 0 {
                list.append("\(tally.done)/\(tally.total) subtasks")
            }
            if let updated = thread.updatedAt?.trimmed.nilIfEmpty {
                list.append(RelativeTime.string(from: updated, suffix: true))
            }
            return list
        }()
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(JazFont.ui(11))
                .foregroundStyle(JazTheme.ink3)
                .lineLimit(1)
        }
    }
}

private struct ProjectTodoProgressView: View {
    let todo: ProjectTodoProgress
    var expanded: Binding<Bool>?

    private var totalCount: Int {
        max(todo.total, todo.items.count)
    }

    private var fraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1, max(0, Double(todo.completed) / Double(totalCount)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ProgressView(value: fraction)
                    .tint(JazTheme.primary)
                    .frame(maxWidth: 72)

                Text("\(todo.completed)/\(totalCount)")
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink2)

                if let active = todo.activeItem {
                    Text(active.content)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(1)
                } else if let explanation = todo.explanation?.trimmed.nilIfEmpty {
                    Text(explanation)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if let expanded, todo.items.count > 1 {
                    Button {
                        expanded.wrappedValue.toggle()
                    } label: {
                        Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .buttonStyle(.plain)
                }
            }

            if expanded?.wrappedValue == true {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(todo.items) { item in
                        HStack(spacing: 6) {
                            Image(systemName: todoIcon(for: item.status))
                                .font(.system(size: 11))
                                .foregroundStyle(todoTint(for: item.status))
                            Text(item.content)
                                .font(JazFont.ui(12))
                                .foregroundStyle(item.status == "completed" ? JazTheme.ink3 : JazTheme.ink2)
                                .strikethrough(item.status == "completed")
                                .lineLimit(2)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func todoIcon(for status: String) -> String {
        switch status {
        case "completed":
            "checkmark.circle.fill"
        case "in_progress":
            "circle.inset.filled"
        default:
            "circle"
        }
    }

    private func todoTint(for status: String) -> Color {
        switch status {
        case "completed":
            .green
        case "in_progress":
            JazTheme.primary
        default:
            JazTheme.ink3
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
