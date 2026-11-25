import SwiftUI

/// Changes a bot's face. Shapes wear the current colour and colours the
/// current shape, so every pick previews exactly what it sets.
struct BotFaceEditor: View {
    let botID: String

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(BotStore.self) private var bots
    @Environment(\.dismiss) private var dismiss

    private var canWrite: Bool {
        connection?.canWriteWorkspace ?? true
    }

    var body: some View {
        NavigationStack {
            Group {
                if let avatar = bots.bot(botID)?.avatar {
                    VStack(spacing: 16) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                            ForEach(BotShape.allCases, id: \.self) { shape in
                                choice(BotAvatar(shape: shape, color: avatar.color), size: 34, height: 56, selected: shape == avatar.shape, label: shape.rawValue)
                            }
                        }
                        Divider().overlay(JazTheme.border)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                            ForEach(BotColor.allCases, id: \.self) { color in
                                choice(BotAvatar(shape: avatar.shape, color: color), size: 26, height: 44, selected: color == avatar.color, label: color.rawValue)
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .background(JazTheme.bg)
            .navigationTitle("Face")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
    }

    private func choice(_ avatar: BotAvatar, size: CGFloat, height: CGFloat, selected: Bool, label: String) -> some View {
        Button {
            guard canWrite, !selected else { return }
            bots.startUpdate(botID, BotPatch(avatar: avatar))
        } label: {
            BotFace(avatar: avatar, size: size)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(selected ? JazTheme.surface3 : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!canWrite)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
