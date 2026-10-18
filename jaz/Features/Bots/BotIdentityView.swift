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
                        card(name, file: bots.files[bot.id]?[name])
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
/// meanwhile are never overwritten unseen. Leaving saves; an edit that
/// cannot be saved waits in the store for the next visit.
struct BotFileEditorView: View {
    let bot: Bot
    let name: BotFileName

    @Environment(BotStore.self) private var bots

    @State private var draft: BotFileDraft?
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let label = draft?.statusLabel {
                    Text(label)
                        .font(JazFont.ui(13))
                        .foregroundStyle(draft?.state == .saving ? JazTheme.ink3 : JazTheme.danger)
                }
            }
        }
        .task {
            guard draft == nil else { return }
            draft = await bots.draft(botID: bot.id, name: name)
            focused = true
        }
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
            notice(draft)
        }
    }

    /// What to do about an edit that did not save.
    @ViewBuilder
    private func notice(_ draft: BotFileDraft) -> some View {
        switch draft.state {
        case .conflict:
            BotFileNotice(text: "\(bot.name) changed \(name.label) while you were editing.") {
                Button("Use theirs") {
                    Task { await draft.takeTheirs() }
                }
                .buttonStyle(.bordered)
                Button("Keep mine") {
                    Task { await draft.keepMine() }
                }
                .buttonStyle(.borderedProminent)
            }
        case let .failed(message):
            BotFileNotice(text: "Couldn't save: \(message)") {
                Button("Discard") {
                    draft.discard()
                }
                .buttonStyle(.bordered)
                Button("Retry") {
                    Task { await draft.save() }
                }
                .buttonStyle(.borderedProminent)
            }
        case .saved, .saving:
            EmptyView()
        }
    }
}

private struct BotFileNotice<Actions: View>: View {
    var text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(JazFont.ui(14))
                .foregroundStyle(JazTheme.ink2)
            HStack(spacing: 8) {
                actions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(JazTheme.surface)
    }
}

/// The text being edited and how its saving stands. Saves are chained, so
/// each goes over the version the one before it wrote.
@MainActor
@Observable
final class BotFileDraft {
    enum State: Equatable {
        case saved
        case saving
        /// The bot changed the file since it was read.
        case conflict
        case failed(String)
    }

    private(set) var text: String
    private(set) var state = State.saved
    /// The file as last read or written, which discarding returns to.
    private var savedText: String
    private var version: String
    private var edited = false
    private var pending: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private let name: BotFileName
    private let botID: String
    private unowned let store: BotStore

    init(file: BotFile, botID: String, store: BotStore) {
        text = file.content
        savedText = file.content
        version = file.version
        name = file.name
        self.botID = botID
        self.store = store
    }

    /// Whether the draft holds what the file does not yet: an edit unsaved,
    /// or one being saved.
    var isPending: Bool {
        edited || state == .saving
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
            let content = text
            switch await store.saveFile(botID: botID, name: name, content: content, version: version) {
            case let .saved(file):
                version = file.version
                savedText = content
                state = edited ? .saving : .saved
            case .conflict:
                edited = true
                state = .conflict
            case let .failed(message):
                edited = true
                state = .failed(message)
            }
        }
        chain = next
        await next.value
    }

    /// Drops the person's edit for the text last read or written.
    func discard() {
        pending?.cancel()
        text = savedText
        edited = false
        state = .saved
    }

    /// Drops the person's edit for the file as the bot left it.
    func takeTheirs() async {
        guard let current = await latest() else { return }
        version = current.version
        savedText = current.content
        discard()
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
        await store.refreshFiles(botID: botID)
        return store.files[botID]?[name]
    }
}
