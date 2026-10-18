import SwiftUI

/// Where the bot panel leads: a routine, an identity file, or a message
/// between bots shown in full.
enum BotPanelDestination: Hashable {
    case routine(String)
    case file(BotFileName)
    case message(BotActivityItem)
}

/// What a bot's panel shows, as the desktop's: what it does, its routines,
/// who it is, and the agent it runs on.
private enum BotPanelTab: String, CaseIterable {
    case activity = "Activity"
    case routines = "Routines"
    case identity = "Identity"
    case agent = "Agent"
}

/// A bot's panel: its face and name over Activity, Routines, Identity and
/// Agent; a group's name and members.
struct BotDetailsView: View {
    let botID: String
    var focusesName = false

    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var tab = BotPanelTab.activity
    @State private var path: [BotPanelDestination] = []
    @State private var editingFace = false
    @State private var pendingAgent: String?
    @State private var confirmingDelete = false
    @State private var saving = false
    @FocusState private var nameFocused: Bool

    private var bot: Bot? {
        bots.bot(botID)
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
            .navigationTitle(bot?.isGroup == true ? "Group" : "Bot")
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
                    case let .routine(id):
                        BotRoutineDetailView(bot: bot, routineID: id, onOpenThread: openThread)
                    case let .file(name):
                        BotFileEditorView(bot: bot, name: name)
                    case let .message(item):
                        BotMessageView(item: item)
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            name = bot?.name ?? ""
            if focusesName {
                nameFocused = true
            }
        }
        .task(id: botID) {
            guard bot?.isGroup == false else { return }
            async let routines: Void = bots.loadRoutines(botID: botID)
            async let files: Void = bots.loadFiles(botID: botID)
            async let activity: Void = bots.pollActivityUntilCancelled(botID: botID)
            _ = await (routines, files, activity)
        }
        .onChange(of: tab) { _, tab in
            switch tab {
            case .routines:
                Task { await bots.loadRoutines(botID: botID) }
            case .identity:
                Task { await bots.loadFiles(botID: botID) }
            case .activity, .agent:
                break
            }
        }
    }

    /// A side chat opens as its thread, in place of the bot.
    private func openThread(_ id: String) {
        dismiss()
        navigation.selectSession(id)
    }

    private func form(_ bot: Bot) -> some View {
        List {
            Section {
                VStack(spacing: 14) {
                    if bot.isGroup {
                        BotIcon(bot: bot, size: 72)
                    } else {
                        faceButton(bot)
                    }
                    TextField("Name", text: $name)
                        .font(JazFont.ui(20, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit(saveName)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                                .fill(JazTheme.surface)
                        )
                    if !bot.isGroup {
                        Picker("Section", selection: $tab) {
                            ForEach(BotPanelTab.allCases, id: \.self) { tab in
                                Text(tab.rawValue).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if bot.isGroup {
                membersSection(bot)
                deleteSection(bot)
            } else {
                switch tab {
                case .activity:
                    BotActivitySections(bot: bot, onOpenThread: openThread)
                case .routines:
                    BotRoutineSections(bot: bot)
                case .identity:
                    BotIdentitySection(bot: bot) { path.append(.file($0)) }
                case .agent:
                    agentSection(bot)
                    if !bot.isMain {
                        deleteSection(bot)
                    }
                }
            }
        }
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
                        navigation.returnHome()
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

    // MARK: Face

    /// The face, live with the bot's mood; tapping it changes the face.
    private func faceButton(_ bot: Bot) -> some View {
        Button {
            editingFace = true
        } label: {
            BotFace(avatar: bot.avatar, size: 64, mood: bot.mood, live: true)
                .frame(width: 72, height: 72)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil")
                        .font(.jazSystem(11, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(JazTheme.surface))
                        .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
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
        let locked = bot.isWorking || saving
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
        } header: {
            Text("Agent")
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
                    Button {
                        save(BotPatch(members: members.filter { $0 != memberID }))
                    } label: {
                        Image(systemName: "minus.circle")
                            .font(.jazSystem(17))
                            .foregroundStyle(JazTheme.ink3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(members.count <= 2 || saving)
                    .accessibilityLabel("Remove \(member?.name ?? "bot")")
                }
            }
            if !others.isEmpty {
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
                .disabled(saving)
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
        let trimmed = name.trimmed
        guard let bot, !trimmed.isEmpty, trimmed != bot.name else { return }
        Task { await bots.rename(bot.id, to: trimmed) }
    }

    private func save(_ patch: BotPatch) {
        saving = true
        Task {
            await bots.update(botID, patch)
            saving = false
        }
    }
}
