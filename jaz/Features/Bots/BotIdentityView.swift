import SwiftUI

/// Who a bot is and what it knows: its AGENTS.md and MEMORY.md as two cards
/// washed in its colour, each opening its editor once the files are loaded.
struct BotIdentitySection: View {
    let bot: Bot
    let panel: BotPanel
    var onOpen: (BotFileName) -> Void

    var body: some View {
        Section {
            // Buttons rather than links: two links in one row would share
            // the row's tap and show its disclosure arrows.
            HStack(spacing: 8) {
                ForEach(BotFileName.allCases) { name in
                    Button {
                        onOpen(name)
                    } label: {
                        card(name, file: panel.files?[name])
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(panel.files == nil)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        if panel.files == nil {
            BotPanelLoading(panel: panel)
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

/// A bot's AGENTS.md or MEMORY.md, edited as markdown. Leaving saves; an
/// edit that cannot be saved waits in the panel for the next visit.
struct BotFileEditorView: View {
    let bot: Bot
    let panel: BotPanel
    let name: BotFileName

    @State private var draft: BotFileDraft?
    @State private var openError: String?
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let draft {
                editor(draft)
            } else if let openError {
                ErrorNotice(
                    message: "Couldn't open \(name.label): \(openError)",
                    action: ErrorNoticeAction(label: "Try again", systemImage: "arrow.clockwise") {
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
            if let draft {
                Task { await draft.save() }
            }
        }
    }

    private func open() async {
        guard draft == nil else { return }
        openError = nil
        do {
            draft = try await panel.draft(name)
            focused = true
        } catch {
            openError = error.localizedDescription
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
