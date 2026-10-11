import SwiftUI

/// A group of two or more bots, named after its members unless named here.
struct NewBotGroupSheet: View {
    var onCreated: (Bot) -> Void

    @Environment(BotStore.self) private var bots
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selected: [String] = []
    @State private var creating = false

    private var candidates: [Bot] {
        BotDirectory.unpinned(bots.bots.filter { !$0.isGroup })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Name (optional)", text: $name)
                        .font(JazFont.ui(16))
                        .listRowBackground(JazTheme.surface)
                }
                Section {
                    ForEach(candidates) { bot in
                        Button {
                            toggle(bot.id)
                        } label: {
                            HStack(spacing: 12) {
                                BotFace(avatar: bot.avatar, size: 28)
                                Text(bot.name)
                                    .font(JazFont.ui(16))
                                    .foregroundStyle(JazTheme.ink)
                                Spacer()
                                PickerSelectionMark(selected: selected.contains(bot.id))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(JazTheme.surface)
                        .accessibilityAddTraits(selected.contains(bot.id) ? .isSelected : [])
                    }
                } header: {
                    Text("Bots")
                } footer: {
                    Text("A group needs two bots.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(JazTheme.bg)
            .navigationTitle("New group chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Create", action: create)
                        .fontWeight(.semibold)
                        .disabled(selected.count < 2 || creating)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func toggle(_ id: String) {
        if let index = selected.firstIndex(of: id) {
            selected.remove(at: index)
        } else {
            selected.append(id)
        }
    }

    private func create() {
        let members = selected
        let typed = name.trimmed
        let fallback = members.compactMap { bots.bot($0)?.name }.joined(separator: ", ")
        creating = true
        Task {
            let group = await bots.createGroup(name: typed.isEmpty ? fallback : typed, members: members)
            creating = false
            guard let group else { return }
            dismiss()
            onCreated(group)
        }
    }
}
