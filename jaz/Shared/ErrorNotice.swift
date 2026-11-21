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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(JazTheme.danger)
                        .frame(width: 6, height: 6)
                    Text("ERROR")
                        .font(JazFont.ui(11, weight: .semibold))
                        .tracking(0.88)
                        .foregroundStyle(JazTheme.danger)
                        .accessibilityLabel("Error")
                    if let context, !context.trimmed.isEmpty {
                        Text(context)
                            .font(JazFont.mono(11))
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    copyError()
                } label: {
                    LucideGlyph(icon: copied ? .check : .copy, size: 14)
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 32, height: 32)
                        // The glyph keeps desktop's size; the touch target is a full 44.
                        .padding(6)
                        .contentShape(Circle())
                }
                .buttonStyle(QuietFillButtonStyle(shape: Circle(), inset: 6))
                .padding(.vertical, -12)
                .padding(.trailing, -12)
                .accessibilityLabel(copied ? "Copied error" : "Copy error")
                .accessibilityHint("Copies the diagnostic message")
            }

            Text(renderedMessage)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, 6)

            if let action {
                Button {
                    action.action()
                } label: {
                    Label {
                        Text(action.label)
                    } icon: {
                        LucideGlyph(icon: action.icon, size: 13)
                    }
                    .labelStyle(.titleAndIcon)
                    .font(JazFont.ui(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink2)
                    .opacity(action.disabled ? 0.5 : 1)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    // Desktop's 32-point button, reachable as a 44-point target.
                    .padding(.vertical, 6)
                    .contentShape(Capsule())
                }
                .buttonStyle(QuietFillButtonStyle(shape: Capsule(), inset: 6))
                .disabled(action.disabled)
                // Hung into the card's padding so the icon lines up with the message.
                .padding(.leading, -12)
                .padding(.top, 4)
                .padding(.bottom, -6)
                .accessibilityHint(action.accessibilityHint ?? "")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.danger.opacity(0.25), lineWidth: 1)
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

/// Desktop's hover fill for a button that rests bare, shown while pressed.
/// `inset` is the padding the label carries only to widen its touch target.
private struct QuietFillButtonStyle<Fill: Shape>: ButtonStyle {
    var shape: Fill
    var inset: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                shape
                    .fill(JazTheme.surface2)
                    .padding(inset)
                    .opacity(configuration.isPressed ? 1 : 0)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
