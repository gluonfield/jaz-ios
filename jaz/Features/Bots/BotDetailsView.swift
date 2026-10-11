import SwiftUI

/// A bot's face, name, agent and routines; a group's name and members.
struct BotDetailsView: View {
    let botID: String
    var focusesName = false

    @Environment(BotStore.self) private var bots
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var pendingAgent: String?
    @State private var confirmingDelete = false
    @State private var saving = false
    @FocusState private var nameFocused: Bool

    private var bot: Bot? {
        bots.bot(botID)
    }

    var body: some View {
        NavigationStack {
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
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            name = bot?.name ?? ""
            if focusesName {
                nameFocused = true
            }
        }
        .task(id: botID) {
            if bot?.isGroup == false {
                await bots.loadRoutines(botID: botID)
            }
        }
    }

    private func form(_ bot: Bot) -> some View {
        List {
            Section {
                VStack(spacing: 14) {
                    BotIcon(avatars: bots.avatars(for: bot), size: 72, working: bot.isWorking)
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
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if bot.isGroup {
                membersSection(bot)
            } else {
                faceSection(bot)
                agentSection(bot)
                routinesSection(bot)
            }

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
        .scrollContentBackground(.hidden)
        .confirmationDialog(
            "Delete \(bot.name)?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task {
                    if await bots.delete(bot.id) {
                        dismiss()
                        navigation.showBots()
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

    private func faceSection(_ bot: Bot) -> some View {
        Section("Face") {
            LazyVGrid(columns: faceColumns, spacing: 4) {
                ForEach(BotShape.allCases, id: \.self) { shape in
                    avatarChoice(
                        BotAvatar(shape: shape, color: bot.avatar.color),
                        selected: shape == bot.avatar.shape,
                        label: shape.rawValue
                    )
                }
            }
            .padding(.vertical, 4)
            LazyVGrid(columns: faceColumns, spacing: 4) {
                ForEach(BotColor.allCases, id: \.self) { color in
                    avatarChoice(
                        BotAvatar(shape: bot.avatar.shape, color: color),
                        selected: color == bot.avatar.color,
                        label: color.rawValue
                    )
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(JazTheme.surface)
    }

    private var faceColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 44, maximum: 52), spacing: 4)]
    }

    private func avatarChoice(_ avatar: BotAvatar, selected: Bool, label: String) -> some View {
        Button {
            guard !selected else { return }
            save(BotPatch(avatar: avatar))
        } label: {
            BotFace(avatar: avatar, size: 32)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(selected ? JazTheme.surface3 : Color.clear)
                )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(saving)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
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

    // MARK: Routines

    private func routinesSection(_ bot: Bot) -> some View {
        Section("Routines") {
            let routines = bots.routines[bot.id]
            if let routines, !routines.isEmpty {
                ForEach(routines) { routine in
                    routineRow(routine, botID: bot.id)
                }
            } else {
                Text(routines == nil ? "Loading…" : "Ask \(bot.name) to schedule something.")
                    .font(JazFont.ui(14))
                    .foregroundStyle(JazTheme.ink3)
            }
        }
        .listRowBackground(JazTheme.surface)
    }

    private func routineRow(_ routine: BotRoutine, botID: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(routine.name)
                    .font(JazFont.ui(15))
                    .foregroundStyle(routine.isPaused ? JazTheme.ink3 : JazTheme.ink)
                    .lineLimit(1)
                Text(routineDetail(routine))
                    .font(JazFont.ui(12))
                    .foregroundStyle(routineTone(routine))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                Button {
                    Task { await bots.runRoutine(routine, botID: botID) }
                } label: {
                    Label("Run now", systemImage: "play")
                }
                Button {
                    Task { await bots.toggleRoutine(routine, botID: botID) }
                } label: {
                    Label(routine.isPaused ? "Enable" : "Disable", systemImage: routine.isPaused ? "power" : "poweroff")
                }
                Button(role: .destructive) {
                    Task { await bots.deleteRoutine(routine, botID: botID) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.jazSystem(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink2)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(routine.name) actions")
        }
    }

    private func routineDetail(_ routine: BotRoutine) -> String {
        var parts: [String] = []
        switch routine.lastRunStatus {
        case "running": parts.append("Running now")
        case "failed", "error": parts.append("Last run failed")
        default: break
        }
        if let trigger = routine.triggerText {
            parts.append(trigger)
        }
        if routine.isPaused {
            parts.append("Disabled")
        } else if let next = routine.nextRunAt.flatMap(ISODate.parse) {
            parts.append("next \(BotChatTime.string(next))")
        }
        return parts.isEmpty ? "Scheduled" : parts.joined(separator: " · ")
    }

    private func routineTone(_ routine: BotRoutine) -> Color {
        switch routine.lastRunStatus {
        case "running": JazTheme.running
        case "failed", "error": JazTheme.danger
        default: JazTheme.ink3
        }
    }

    // MARK: Members

    private func membersSection(_ bot: Bot) -> some View {
        let members = bot.members ?? []
        let others = BotDirectory.unpinned(bots.bots.filter { !$0.isGroup && !members.contains($0.id) })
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
