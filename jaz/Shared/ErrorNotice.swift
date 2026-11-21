// Generic inline error banner shown across the app (chat, thread context,
// new chat). Extracted from NewChatView, where it did not belong.

import SwiftUI

struct ErrorNoticeAction {
    var label: String
    var icon: LucideIcon
    var disabled = false
    var accessibilityHint: String? = nil
    var action: @MainActor () -> Void
}

struct ErrorNotice: View {
    var message: String
    var context: String? = nil
    var findHighlight: TextFindHighlight? = nil
    var action: ErrorNoticeAction? = nil
    @State private var copied = false
    @State private var copyToken = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Circle()
                    .fill(JazTheme.danger)
                    .frame(width: 7, height: 7)
                Text("Error")
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.danger)
                if let context, !context.trimmed.isEmpty {
                    Text(context)
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button {
                    copyError()
                } label: {
                    LucideGlyph(icon: copied ? .check : .copy, size: 14)
                        .foregroundStyle(copied ? JazTheme.ok : JazTheme.ink3)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(JazTheme.surface2))
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel(copied ? "Copied error" : "Copy error")
                .accessibilityHint("Copies the diagnostic message")
            }

            Text(renderedMessage)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if let action {
                Button {
                    action.action()
                } label: {
                    Label {
                        Text(action.label)
                    } icon: {
                        LucideGlyph(icon: action.icon, size: 13)
                    }
                    .font(JazFont.ui(13, weight: .medium))
                    .foregroundStyle(action.disabled ? JazTheme.ink3 : JazTheme.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(
                        Capsule(style: .continuous)
                            .fill(action.disabled ? JazTheme.surface2.opacity(0.7) : JazTheme.surface2)
                    )
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(action.disabled)
                .accessibilityHint(action.accessibilityHint ?? "")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.danger.opacity(0.28), lineWidth: 0.75)
        )
    }

    private var copyPayload: String {
        let trimmedContext = context?.trimmed ?? ""
        guard !trimmedContext.isEmpty else { return message }
        return "\(trimmedContext)\n\(message)"
    }

    private var renderedMessage: AttributedString {
        var attributed = AttributedString(message)
        attributed.font = JazFont.ui(13)
        attributed.foregroundColor = JazTheme.ink
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }

    private func copyError() {
        UIPasteboard.general.string = copyPayload
        copied = true
        let token = UUID()
        copyToken = token
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copyToken == token {
                copied = false
            }
        }
    }
}
