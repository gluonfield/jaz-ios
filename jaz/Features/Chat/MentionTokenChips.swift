import SwiftUI

struct MentionTokenChips: View {
    @Binding var draft: ComposerDraft
    var focus: FocusState<Bool>.Binding

    var body: some View {
        if !draft.tokens.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(draft.visibleTokens, id: \.display) { token in
                    HStack(spacing: 6) {
                        Image(systemName: systemImage(for: token))
                            .font(.jazSystem(11, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .frame(width: 14)
                        Text(token.display)
                            .font(token.display.first == "@" && !Self.namesBot(token) ? JazFont.mono(11, weight: .medium) : JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            draft.remove(token)
                            focus.wrappedValue = true
                        } label: {
                            Image(systemName: "xmark")
                                .font(.jazSystem(9, weight: .bold))
                                .foregroundStyle(JazTheme.ink3)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(JazTheme.surface2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(token.display)")
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 3)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(JazTheme.primarySoft))
                    .overlay(Capsule().strokeBorder(JazTheme.primary.opacity(0.24), lineWidth: 0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func namesBot(_ token: InlineMentionToken) -> Bool {
        MentionCodec.decode(token.expansion).first?.mention?.botID != nil
    }

    private func systemImage(for token: InlineMentionToken) -> String {
        token.display.first == "$" ? "sparkles" : "at"
    }
}
