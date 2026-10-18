import Observation
import SwiftUI

/// Who a bot is and what it knows: its AGENTS.md and MEMORY.md as two cards
/// washed in its colour, each opening its editor.
struct BotIdentitySection: View {
    let bot: Bot
    var onOpen: (BotFileName) -> Void

    @Environment(BotStore.self) private var bots

    var body: some View {
        Section {
            // Buttons rather than links: two links in one row would share
            // the row's tap and show its disclosure arrows.
            HStack(spacing: 8) {
                ForEach(BotFileName.allCases) { name in
                    Button {
                        onOpen(name)
                    } label: {
                        card(name, file: bots.files[bot.id]?.first { $0.name == name })
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private func card(_ name: BotFileName, file: BotFile?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name.label)
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(name.about)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
            Text(updated(file))
                .font(JazFont.ui(12))
                .monospacedDigit()
                .foregroundStyle(JazTheme.ink3)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        .padding(12)
        .background(alignment: .bottomTrailing) {
            BotSilhouette(avatar: bot.avatar, size: 96)
                .scaleEffect(x: name == .memory ? -1 : 1)
                .rotationEffect(.degrees(name == .memory ? 8 : -8))
                .opacity(0.3)
                .offset(x: 28, y: 44)
        }
        .background(bot.avatar.color.fill.mix(with: JazTheme.bg, by: 0.9))
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    private func updated(_ file: BotFile?) -> String {
        guard let file else { return "" }
        guard let date = file.updatedDate else { return "Not written yet" }
        return "Updated \(date.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

/// A bot's AGENTS.md or MEMORY.md, edited as markdown. Only the person's
/// edits are saved, each over the version read, so the bot's own writes
/// meanwhile are never overwritten unseen.
struct BotFileEditorView: View {
    let bot: Bot
    let name: BotFileName

    @Environment(BotStore.self) private var bots
    @Environment(\.dismiss) private var dismiss

    @State private var draft: BotFileDraft?
    @State private var confirmingDiscard = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let draft {
                editor(draft)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(JazTheme.bg)
        .navigationTitle(name.label)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(draft != nil)
        .toolbar {
            if draft != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await leave() }
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel("Back")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let label = draft?.statusLabel {
                    Text(label)
                        .font(JazFont.ui(13))
                        .foregroundStyle(draft?.state == .saving ? JazTheme.ink3 : JazTheme.danger)
                }
            }
        }
        .confirmationDialog("Discard your edits to \(name.label)?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                dismiss()
            }
        }
        .task {
            if bots.files[bot.id] == nil {
                await bots.loadFiles(botID: bot.id)
            }
            if draft == nil, let file = bots.files[bot.id]?.first(where: { $0.name == name }) {
                draft = BotFileDraft(file: file, botID: bot.id, store: bots)
                focused = true
            }
        }
        // Any other way out still saves what it can.
        .onDisappear {
            if let draft {
                Task { await draft.save() }
            }
        }
    }

    private func editor(_ draft: BotFileDraft) -> some View {
        VStack(spacing: 0) {
            TextEditor(text: Binding(get: { draft.text }, set: { draft.edit($0) }))
                .font(JazFont.ui(16))
                .foregroundStyle(JazTheme.ink)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(.horizontal, 12)
                .accessibilityLabel(name.label)
            if draft.state == .conflict {
                conflict(draft)
            }
        }
    }

    private func conflict(_ draft: BotFileDraft) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(bot.name) changed \(name.label) while you were editing.")
                .font(JazFont.ui(14))
                .foregroundStyle(JazTheme.ink2)
            HStack(spacing: 8) {
                Button("Use theirs") {
                    Task { await draft.takeTheirs() }
                }
                .buttonStyle(.bordered)
                Button("Keep mine") {
                    Task { await draft.keepMine() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(JazTheme.surface)
    }

    /// Leaving saves first, and stays on an edit that could not be saved
    /// unless the person discards it.
    private func leave() async {
        guard let draft else {
            dismiss()
            return
        }
        if draft.state != .conflict {
            await draft.save()
        }
        if draft.hasUnsavedEdit {
            confirmingDiscard = true
        } else {
            dismiss()
        }
    }
}

/// The text being edited and how its saving stands. Saves are chained, so
/// each goes over the version the one before it wrote.
@MainActor
@Observable
final class BotFileDraft {
    enum State {
        case saved
        case saving
        case conflict
        case failed
    }

    private(set) var text: String
    private(set) var state = State.saved
    private var version: String
    private var edited = false
    private var pending: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private let name: BotFileName
    private let botID: String
    private let store: BotStore

    init(file: BotFile, botID: String, store: BotStore) {
        text = file.content
        version = file.version
        name = file.name
        self.botID = botID
        self.store = store
    }

    var hasUnsavedEdit: Bool {
        edited
    }

    var statusLabel: String? {
        switch state {
        case .saved: nil
        case .saving: "Saving…"
        case .conflict: "Not saved"
        case .failed: "Couldn't save"
        }
    }

    /// Saves 0.8s after the person stops typing.
    func edit(_ next: String) {
        guard next != text else { return }
        text = next
        edited = true
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    func save() async {
        pending?.cancel()
        let previous = chain
        let next = Task {
            await previous?.value
            guard edited, state != .conflict else { return }
            edited = false
            state = .saving
            switch await store.saveFile(botID: botID, name: name, content: text, version: version) {
            case let .saved(file):
                version = file.version
                state = edited ? .saving : .saved
            case .conflict:
                edited = true
                state = .conflict
            case .failed:
                edited = true
                state = .failed
            }
        }
        chain = next
        await next.value
    }

    /// Drops the person's edit for the file as the bot left it.
    func takeTheirs() async {
        guard let current = await latest() else { return }
        version = current.version
        text = current.content
        edited = false
        state = .saved
    }

    /// Saves the person's edit over the bot's newer version.
    func keepMine() async {
        guard let current = await latest() else { return }
        version = current.version
        state = .saved
        edited = true
        await save()
    }

    private func latest() async -> BotFile? {
        await store.loadFiles(botID: botID)
        return store.files[botID]?.first { $0.name == name }
    }
}
