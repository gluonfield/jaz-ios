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

/// The views that fly between a bot's chat bar and its panel as the panel's
/// sheet rises and falls.
nonisolated enum BotDetailsHero {
    static let avatar = "avatar"
    static let name = "name"
}

/// A bot's panel, one page as a contact's: its face and name, then what it
/// runs now, its routines and what it did lately, then who it is and the
/// agent it runs on. A group's: its face, name and members.
struct BotDetailsView: View {
    let botID: String
    var focusesName = false
    /// Flies the face and name in from the chat's bar as the panel rises.
    let hero: SheetHero

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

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
    @FocusState private var nameFocused: Bool

    private var bot: Bot? {
        bots.bot(botID)
    }

    private var panel: BotPanel {
        bots.panel(botID)
    }

    private var connectedThreadSessions: [JazSession] {
        sessionStore.sessions + sessionStore.archivedSessions + (bots.sideChats[botID] ?? [])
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
                        saveName()
                        dismiss()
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
                        BotActivityPage(panel: panel, onOpenThread: openThread)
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
        .sheetHeroSheet(hero)
        .onAppear {
            name = bot?.name ?? ""
            sentName = name
            if focusesName && canWrite {
                nameFocused = true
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
        // A new name is in the chat's bar by the time the name lands there.
        .onChange(of: hero.isFlying) { _, flying in
            if flying {
                saveName()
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

    /// A side chat opens as its thread, in place of the bot.
    private func openThread(_ id: String) {
        saveName()
        dismiss()
        navigation.selectSession(id)
    }

    /// How many done or stopped tasks the panel lists before its Activity
    /// page takes over.
    private static let finishedTasksShown = 3

    private func form(_ bot: Bot) -> some View {
        List {
            header(bot)
            if bot.isGroup {
                membersSection(bot)
                if canWrite {
                    deleteSection(bot)
                }
            } else {
                if let activity = panel.activity {
                    BotTaskSections(tasks: activity.tasks, finishedLimit: Self.finishedTasksShown)
                    BotNowSection(items: activity.events, onOpenThread: openThread)
                } else {
                    BotPanelLoading(panel: panel)
                }
                if let routines = panel.routines {
                    BotRoutinesSection(bot: bot, routines: routines)
                } else if panel.activity != nil {
                    BotPanelLoading(panel: panel)
                }
                if let activity = panel.activity {
                    BotRecentActivitySection(items: activity.events, onOpenThread: openThread)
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
                        dismiss()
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
                let targetAgent = connection?.isCloud == true
                    ? (sessionStore.agentSettings?.canonicalAgent(for: agent) ?? AgentCatalog.canonical(agent))
                    : agent
                save(BotPatch(agent: targetAgent))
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
                    BotIcon(bot: bot, size: 72, live: true)
                        .sheetHero(BotDetailsHero.avatar, .destination, in: hero)
                } else {
                    faceButton(bot)
                }
                if canWrite {
                    TextField("Name", text: $name)
                        .font(JazFont.ui(22, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .multilineTextAlignment(.center)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit(saveName)
                        .onChange(of: nameFocused) { _, focused in
                            if !focused {
                                saveName()
                            }
                        }
                        .opacity(hero.isFlying ? 0 : 1)
                        // The field does not say where its text is drawn; the
                        // same text laid over it does.
                        .background {
                            nameInFlight(name)
                                .opacity(0)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                                .fill(nameFocused ? JazTheme.surface : .clear)
                        )
                } else {
                    nameInFlight(bot.name)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                }
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
    }

    /// The name as the panel draws it, which is how it lands from the bar.
    private func nameInFlight(_ name: String) -> some View {
        Text(name)
            .font(JazFont.ui(22, weight: .semibold))
            .foregroundStyle(JazTheme.ink)
            .lineLimit(1)
            .sheetHero(BotDetailsHero.name, .destination, in: hero)
    }

    // MARK: Face

    /// The face, live with the bot's mood; tapping it changes the face.
    private func faceButton(_ bot: Bot) -> some View {
        Button {
            editingFace = true
        } label: {
            BotFace(avatar: bot.avatar, size: 64, mood: bot.mood, live: true)
                .sheetHero(BotDetailsHero.avatar, .destination, in: hero)
                .frame(width: 72, height: 72)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil")
                        .font(.jazSystem(11, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(JazTheme.surface))
                        .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
                        // The pencil waits for the face to land.
                        .opacity(hero.isFlying ? 0 : 1)
                        .animation(hero.isFlying ? nil : .easeOut(duration: 0.15), value: hero.isFlying)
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
        let rawAgent = bot.agent ?? ""
        let settings = sessionStore.agentSettings
        let agent = settings?.matchingAgentKey(for: rawAgent) ?? rawAgent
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
        sessionStore.agentSettings?.agentDisplayName(for: agent)
            ?? AgentCatalog.visual(for: agent).displayName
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

/// A section's name with how many it holds beside it, quieter.
struct BotPanelCountHeader: View {
    let title: String
    let count: Int
    var tint: Color?

    var body: some View {
        HStack(spacing: 6) {
            if let tint {
                Text(title)
                    .foregroundStyle(tint)
            } else {
                Text(title)
            }
            Text(count, format: .number)
                .monospacedDigit()
                .fontWeight(.regular)
                .opacity(0.7)
        }
        .accessibilityElement(children: .combine)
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
