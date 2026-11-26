import SwiftUI

/// Where the bot panel leads: all its activity, a routine, an identity file,
/// or a message between bots shown in full.
enum BotPanelDestination: Hashable {
    case task(Int)
    case activity
    case routine(String)
    case file(BotFileName)
    case message(BotActivityItem)
}

/// A bot's panel, one page as a contact's: its face and name, then what it
/// runs now, its routines and what it did lately, then who it is and the
/// agent it runs on. A group's: its face, name and members.
struct BotDetailsView: View {
    let botID: String
    var focusesName = false
    var heroCoordinator: BotDetailsHeroCoordinator? = nil

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canWrite: Bool {
        connection?.canWriteWorkspace ?? true
    }

    @State private var name = ""
    /// The name last sent, so closing while the field lets go sends it once.
    @State private var sentName = ""
    @State private var path: [BotPanelDestination] = []
    @State private var editingFace = false
    @State private var pendingAgent: String?
    @State private var confirmingDelete = false
    @State private var isScrolledToTop = true
    @State private var appliedInitialFocus = false
    @FocusState private var nameFocused: Bool
    @AccessibilityFocusState private var headerAccessibilityFocused: Bool
    @GestureState private var headerPullDownActive = false

    private var bot: Bot? {
        bots.bot(botID)
    }

    private var panel: BotPanel {
        bots.panel(botID)
    }

    private var connectedThreadSessions: [JazSession] {
        sessionStore.sessions + sessionStore.archivedSessions + (bots.sideChats[botID] ?? [])
    }

    private var hidesDestinationHeroElements: Bool {
        heroCoordinator?.hidesDestinationElements(for: botID, reduceMotion: reduceMotion) == true
    }

    private var editBadgeOpacity: CGFloat {
        heroCoordinator?.editBadgeOpacity(for: botID, reduceMotion: reduceMotion) ?? 1
    }

    private var isInteractiveDismissRoot: Bool {
        path.isEmpty && !editingFace && !confirmingDelete && pendingAgent == nil && !nameFocused
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let bot {
                    form(bot)
                } else {
                    TranscriptStatusLabel(text: "This bot was deleted")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(JazTheme.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        closeDetails()
                    }
                    .fontWeight(.semibold)
                }
            }
            .navigationDestination(for: BotPanelDestination.self) { destination in
                if let bot {
                    switch destination {
                    case let .task(id):
                        BotTaskPage(
                            panel: panel,
                            taskID: id,
                            sessions: connectedThreadSessions,
                            onOpenThread: openThread
                        )
                    case .activity:
                        BotActivityPage(
                            panel: panel,
                            sessions: connectedThreadSessions,
                            onOpenThread: openThread
                        )
                    case let .routine(id):
                        BotRoutineDetailView(bot: bot, panel: panel, routineID: id, onOpenThread: openThread)
                    case let .file(name):
                        BotFileEditorView(bot: bot, panel: panel, name: name)
                    case let .message(item):
                        BotMessageView(item: item)
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            name = bot?.name ?? ""
            sentName = name
            appliedInitialFocus = false
            heroCoordinator?.onWillDismiss = {
                saveName()
                nameFocused = false
                dismissKeyboard()
            }
            heroCoordinator?.setAtRoot(isInteractiveDismissRoot)
            if heroCoordinator == nil || heroCoordinator?.phase == .open {
                applyInitialFocusIfNeeded()
            }
        }
        .onChange(of: heroCoordinator?.phase) { _, phase in
            if phase == .open {
                applyInitialFocusIfNeeded()
            }
        }
        .onChange(of: isInteractiveDismissRoot) { _, isAtRoot in
            heroCoordinator?.setAtRoot(isAtRoot)
        }
        .onChange(of: headerPullDownActive) { _, active in
            if !active {
                heroCoordinator?.cancelInteractiveDismissIfNeeded(reduceMotion: reduceMotion)
            }
        }
        .onChange(of: bot?.name) { _, latest in
            guard let latest, !nameFocused else { return }
            if name != latest {
                name = latest
            }
            if sentName != latest {
                sentName = latest
            }
        }
        // However the panel closes, a new name is kept.
        .onDisappear(perform: saveName)
        // A group's panel lists its members, which the bot list carries.
        .task(id: panel.isBusy) {
            guard bot?.isGroup == false else { return }
            await panel.keepLoaded(every: panel.isBusy ? 3 : 15)
        }
        .task {
            guard bot?.isGroup == false else { return }
            await panel.loadFiles()
        }
    }

    private func closeDetails() {
        saveName()
        nameFocused = false
        dismissKeyboard()
        if let heroCoordinator {
            heroCoordinator.dismiss(reduceMotion: reduceMotion)
        } else {
            dismiss()
        }
    }

    private func closeDetailsImmediately() {
        saveName()
        nameFocused = false
        dismissKeyboard()
        if let heroCoordinator {
            heroCoordinator.dismissImmediately()
        } else {
            dismiss()
        }
    }

    private func applyInitialFocusIfNeeded() {
        guard !appliedInitialFocus else { return }
        appliedInitialFocus = true
        if focusesName && canWrite {
            nameFocused = true
        } else if heroCoordinator != nil {
            Task { @MainActor in
                await Task.yield()
                headerAccessibilityFocused = true
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// A side chat opens as its thread, in place of the bot.
    private func openThread(_ id: String) {
        closeDetailsImmediately()
        navigation.selectSession(id)
    }

    private func form(_ bot: Bot) -> some View {
        let threadGraph = panel.activity.map {
            BotTaskThreadGraph(started: $0.started ?? [:], sessions: connectedThreadSessions)
        }
        return List {
            header(bot)
            if bot.isGroup {
                membersSection(bot)
                if canWrite {
                    deleteSection(bot)
                }
            } else {
                if let activity = panel.activity {
                    BotTasksSection(
                        tasks: activity.owed ?? [],
                        threadGraph: threadGraph
                    )
                    BotNowSection(items: activity.items ?? [], onOpenThread: openThread)
                } else {
                    BotPanelLoading(panel: panel)
                }
                if let routines = panel.routines {
                    BotRoutinesSection(bot: bot, routines: routines)
                } else if panel.activity != nil {
                    BotPanelLoading(panel: panel)
                }
                if let activity = panel.activity {
                    BotRecentActivitySection(
                        items: activity.items ?? [],
                        threadGraph: threadGraph,
                        onOpenThread: openThread
                    )
                }
                BotIdentitySection(panel: panel)
                agentSection(bot)
                if canWrite && !bot.isMain {
                    deleteSection(bot)
                }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .scrollDisabled(heroCoordinator?.isInteractiveDismissing == true)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y <= -geometry.contentInsets.top + 2
        } action: { _, atTop in
            isScrolledToTop = atTop
        }
        .sheet(isPresented: $editingFace) {
            BotFaceEditor(botID: bot.id)
        }
        .confirmationDialog(
            "Delete \(bot.name)?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task {
                    if await bots.delete(bot.id) {
                        closeDetailsImmediately()
                        navigation.route = nil
                    }
                }
            }
        } message: {
            if !bot.isGroup {
                Text("Its routines stop.")
            }
        }
        .alert(
            pendingAgent.map { "Move \(bot.name) to \(agentName($0))?" } ?? "",
            isPresented: Binding(get: { pendingAgent != nil }, set: { if !$0 { pendingAgent = nil } })
        ) {
            Button("Move") {
                guard let agent = pendingAgent else { return }
                save(BotPatch(agent: agent))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let pendingAgent {
                Text("\(agentName(pendingAgent)) starts with a fresh memory; the chat and routines stay.")
            }
        }
    }

    // MARK: Header

    /// The face over the name, which edits in place.
    private func header(_ bot: Bot) -> some View {
        Section {
            VStack(spacing: 6) {
                if bot.isGroup || !canWrite {
                    BotIcon(bot: bot, size: BotDetailsHeroMotion.destinationStaticIconSize)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { rect in
                            heroCoordinator?.updateDestinationAvatarFrame(rect, for: bot.id, editableFace: false)
                        }
                        .opacity(hidesDestinationHeroElements ? 0 : 1)
                } else {
                    faceButton(bot)
                }
                if canWrite {
                    TextField("Name", text: $name)
                        .font(JazFont.ui(BotDetailsHeroMotion.destinationNameFontSize, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .multilineTextAlignment(.center)
                        .focused($nameFocused)
                        .accessibilityFocused($headerAccessibilityFocused)
                        .submitLabel(.done)
                        .onSubmit(saveName)
                        .onChange(of: nameFocused) { _, focused in
                            if !focused {
                                saveName()
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                                .fill(nameFocused ? JazTheme.surface : .clear)
                        )
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { rect in
                            heroCoordinator?.updateDestinationNameFrame(rect, for: bot.id)
                        }
                        .opacity(hidesDestinationHeroElements ? 0 : 1)
                } else {
                    Text(bot.name)
                        .font(JazFont.ui(BotDetailsHeroMotion.destinationNameFontSize, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .accessibilityFocused($headerAccessibilityFocused)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { rect in
                            heroCoordinator?.updateDestinationNameFrame(rect, for: bot.id)
                        }
                        .opacity(hidesDestinationHeroElements ? 0 : 1)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .simultaneousGesture(headerPullDownGesture)
            .onAppear {
                heroCoordinator?.setDestinationHeaderMounted(true, for: bot.id)
            }
            .onDisappear {
                heroCoordinator?.setDestinationHeaderMounted(false, for: bot.id)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
    }

    private var headerPullDownGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($headerPullDownActive) { _, active, _ in
                active = true
            }
            .onChanged { value in
                guard let heroCoordinator, isInteractiveDismissRoot else { return }
                if heroCoordinator.activeDragAxis != .pullDown {
                    guard isScrolledToTop,
                          value.translation.height > 0,
                          value.translation.height > abs(value.translation.width) * 1.25
                    else { return }
                }
                heroCoordinator.updateInteractiveDismiss(translation: value.translation, axis: .pullDown)
            }
            .onEnded { value in
                heroCoordinator?.endInteractiveDismiss(
                    translation: value.translation,
                    predictedEndTranslation: value.predictedEndTranslation,
                    velocity: value.velocity,
                    axis: .pullDown,
                    reduceMotion: reduceMotion
                )
            }
    }

    // MARK: Face

    /// The face, live with the bot's mood; tapping it changes the face.
    private func faceButton(_ bot: Bot) -> some View {
        Button {
            editingFace = true
        } label: {
            BotFace(
                avatar: bot.avatar,
                size: BotDetailsHeroMotion.destinationEditableFaceSize,
                mood: bot.mood,
                live: true
            )
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { rect in
                heroCoordinator?.updateDestinationAvatarFrame(rect, for: bot.id, editableFace: true)
            }
            .opacity(hidesDestinationHeroElements ? 0 : 1)
            .frame(width: 72, height: 72)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "pencil")
                    .font(.jazSystem(11, weight: .semibold))
                    .foregroundStyle(JazTheme.ink2)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(JazTheme.surface))
                    .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
                    .scaleEffect(0.7 + 0.3 * editBadgeOpacity)
                    .opacity(editBadgeOpacity)
            }
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("Change face")
    }

    private func deleteSection(_ bot: Bot) -> some View {
        Section {
            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Text(bot.isGroup ? "Delete group" : "Delete bot")
                    .frame(maxWidth: .infinity)
            }
            .listRowBackground(JazTheme.surface)
        }
    }

    // MARK: Agent

    @ViewBuilder
    private func agentSection(_ bot: Bot) -> some View {
        let agent = bot.agent ?? ""
        let settings = sessionStore.agentSettings
        let models = settings?.models(for: agent) ?? []
        let chosenModel = bot.model?.trimmed ?? ""
        let model = chosenModel.isEmpty ? settings?.defaultModel(for: agent) ?? "" : chosenModel
        let efforts = settings?.reasoningAvailability(for: agent, model: model).options ?? []
        let effort = bot.reasoningEffort ?? ""
        let locked = !canWrite || bot.isWorking
        Section {
            Picker("Agent", selection: Binding(get: { agent }, set: { if $0 != agent { pendingAgent = $0 } })) {
                ForEach(Self.choices(enabledAgents, current: agent), id: \.self) { value in
                    Text(agentName(value)).tag(value)
                }
            }
            .disabled(locked || enabledAgents.isEmpty)

            if !models.isEmpty {
                Picker("Model", selection: Binding(get: { model }, set: { if $0 != model { save(BotPatch(model: $0)) } })) {
                    if model.isEmpty {
                        Text("Default").tag("")
                    }
                    ForEach(Self.choices(models.map(\.value), current: model), id: \.self) { value in
                        Text(NewChatModelCatalog.model(for: value, models: models)?.label ?? value).tag(value)
                    }
                }
                .disabled(locked)
            }

            if !efforts.isEmpty, !model.isEmpty {
                Picker("Reasoning", selection: Binding(get: { effort }, set: { if $0 != effort { save(BotPatch(model: model, reasoningEffort: $0)) } })) {
                    if effort.isEmpty {
                        Text("Default").tag("")
                    }
                    ForEach(Self.choices(efforts.map(\.value), current: effort), id: \.self) { value in
                        Text(efforts.first { $0.value == value }?.label ?? NewChatModelCatalog.reasoningLabel(for: value)).tag(value)
                    }
                }
                .disabled(locked)
            }
        } footer: {
            if bot.isWorking {
                Text("\(bot.name) is working; settings change once it finishes.")
            }
        }
        .listRowBackground(JazTheme.surface)
    }

    /// Picker options that always include the current value, so its row shows it.
    private static func choices(_ values: [String], current: String) -> [String] {
        current.isEmpty || values.contains(current) ? values : [current] + values
    }

    private var enabledAgents: [String] {
        sessionStore.agentSettings?.enabledAgents ?? []
    }

    private func agentName(_ agent: String) -> String {
        AgentCatalog.visual(for: agent).displayName
    }

    // MARK: Members

    private func membersSection(_ bot: Bot) -> some View {
        let members = bot.members ?? []
        let others = BotDirectory.groupCandidates(bots.bots, excluding: members)
        return Section {
            ForEach(members, id: \.self) { memberID in
                let member = bots.bot(memberID)
                HStack(spacing: 12) {
                    BotFace(avatar: member?.avatar ?? .missing, size: 28)
                    Text(member?.name ?? "Deleted bot")
                        .font(JazFont.ui(16))
                        .foregroundStyle(JazTheme.ink)
                    Spacer()
                    if canWrite {
                        Button {
                            save(BotPatch(members: members.filter { $0 != memberID }))
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.jazSystem(17))
                                .foregroundStyle(JazTheme.ink3)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .disabled(members.count <= 2)
                        .accessibilityLabel("Remove \(member?.name ?? "bot")")
                    }
                }
            }
            if canWrite, !others.isEmpty {
                Menu {
                    ForEach(others) { other in
                        Button(other.name) {
                            save(BotPatch(members: members + [other.id]))
                        }
                    }
                } label: {
                    Label("Add bot", systemImage: "plus")
                        .font(JazFont.ui(16))
                }
            }
        } header: {
            Text("Members")
        } footer: {
            if members.count <= 2 {
                Text("A group needs two bots.")
            }
        }
        .listRowBackground(JazTheme.surface)
    }

    // MARK: Saving

    private func saveName() {
        guard canWrite else { return }
        let trimmed = name.trimmed
        guard let bot else { return }
        guard !trimmed.isEmpty else {
            name = bot.name
            sentName = bot.name
            return
        }
        guard trimmed != sentName else { return }
        let previousName = sentName
        sentName = trimmed
        name = trimmed
        let renameTask = bots.startRename(bot.id, to: trimmed)
        Task {
            let succeeded = await renameTask.value
            if !succeeded, sentName == trimmed {
                let reverted = bots.bot(botID)?.name ?? previousName
                name = reverted
                sentName = reverted
            }
        }
    }

    private func save(_ patch: BotPatch) {
        guard canWrite else { return }
        bots.startUpdate(botID, patch)
    }
}

/// Part of the bot panel not loaded yet: loading, or why it could not load
/// and a way to try again.
struct BotPanelLoading: View {
    let panel: BotPanel

    var body: some View {
        Section {
            if let error = panel.loadError {
                ErrorNotice(
                    message: "Couldn't load: \(error)",
                    action: ErrorNoticeAction(label: "Try again", icon: .rotateCw) {
                        Task { await panel.reload() }
                    }
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
        .listRowBackground(Color.clear)
    }
}

/// What an empty part of the bot panel says, as its one row.
struct BotPanelNote: View {
    var text: String

    var body: some View {
        Text(text)
            .font(JazFont.ui(14))
            .foregroundStyle(JazTheme.ink3)
            .listRowBackground(JazTheme.surface)
    }
}

/// A row that leaves the panel for a thread, with the chevron its links show.
struct BotPanelOpenLabel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 8) {
            content
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.jazSystem(13, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }
}
