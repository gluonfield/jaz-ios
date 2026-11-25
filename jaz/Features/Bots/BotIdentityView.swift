import SwiftUI

/// Who a bot is and what it knows: its AGENTS.md and MEMORY.md, each opening
/// its editor.
struct BotIdentitySection: View {
    let panel: BotPanel

    var body: some View {
        Section("Identity") {
            ForEach(BotFileName.allCases) { name in
                NavigationLink(value: BotPanelDestination.file(name)) {
                    row(name, file: panel.files?[name])
                }
                .listRowBackground(JazTheme.surface)
            }
        }
    }

    private func row(_ name: BotFileName, file: BotFile?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name.label)
                    .font(JazFont.ui(15, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                Text(name.about)
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
            }
            Spacer(minLength: 0)
            let draftStatus = panel.draftStatusLabel(name)
            let draftState = panel.draftState(name)
            Text(draftStatus ?? updated(file))
                .font(JazFont.ui(13))
                .monospacedDigit()
                .foregroundStyle(draftStatus != nil && draftState != .saving ? JazTheme.danger : JazTheme.ink3)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func updated(_ file: BotFile?) -> String {
        guard let file else { return "" }
        guard let date = file.updatedDate else { return "Not written yet" }
        return "Updated \(date.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

/// A bot's AGENTS.md or MEMORY.md, edited as markdown. Leaving saves; an
/// edit that cannot be saved waits in the panel for the next visit.
struct BotFileEditorView: View {
    let bot: Bot
    let panel: BotPanel
    let name: BotFileName

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?

    @State private var draft: BotFileDraft?
    @State private var openError: String?

    private var canWrite: Bool {
        connection?.canWriteWorkspace ?? true
    }

    var body: some View {
        Group {
            if let draft {
                editor(draft)
            } else if let openError {
                ErrorNotice(
                    message: "Couldn't open \(name.label): \(openError)",
                    action: ErrorNoticeAction(label: "Try again", icon: .rotateCw) {
                        Task { await open() }
                    }
                )
                .padding(16)
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(JazTheme.bg)
        .navigationTitle(name.label)
        .navigationBarTitleDisplayMode(.inline)
        // The text scrolls under the title; the bar keeps the two apart.
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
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
            await open()
        }
        .onDisappear {
            if canWrite, let draft {
                Task { await draft.save() }
            }
        }
    }

    private func open() async {
        guard draft == nil else { return }
        openError = nil
        do {
            draft = try await panel.draft(name)
        } catch {
            openError = error.localizedDescription
        }
    }

    private func editor(_ draft: BotFileDraft) -> some View {
        VStack(spacing: 0) {
            if canWrite {
                TextEditor(text: Binding(get: { draft.text }, set: { draft.edit($0) }))
                    .font(JazFont.ui(16))
                    .foregroundStyle(JazTheme.ink)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 12)
                    .accessibilityLabel(name.label)
                notice(draft)
            } else {
                ScrollView {
                    Text(draft.text.isEmpty ? "Not written yet." : draft.text)
                        .font(JazFont.ui(16))
                        .foregroundStyle(draft.text.isEmpty ? JazTheme.ink3 : JazTheme.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .accessibilityLabel(name.label)
            }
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
