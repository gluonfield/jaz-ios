import SwiftUI

enum ComposerAction {
    case none
    case stop(stopping: Bool, () -> Void)
    case voice(enabled: Bool, () -> Void)
    case send(enabled: Bool, failedUpload: Bool, queue: (() -> Void)?, () -> Void)
}

struct ComposerBar<Options: View, Accessories: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var placeholder: String
    @Binding var attachmentSource: AttachmentSource?
    @Binding var planRequested: Bool
    var offersPlan: Bool
    var action: ComposerAction
    var recorder: ComposerDictationControls?
    var micDisabled: Bool
    var fieldDisabled = false
    var submissions = 0
    var onRecord: () -> Void
    @ViewBuilder var options: () -> Options
    @ViewBuilder var accessories: () -> Accessories

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            accessories()
            if offersPlan && planRequested {
                Label("Plan", systemImage: "list.bullet.clipboard")
                    .font(.jazSystem(11, weight: .semibold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(JazTheme.primary))
            }
            if let recorder { recorder } else { inputRow }
        }
        .jazInputSurface(compact: true)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Menu {
                AttachmentSourceButtons(source: $attachmentSource)
                if offersPlan {
                    Toggle(isOn: $planRequested) {
                        Label("Plan Mode", systemImage: "list.bullet.clipboard")
                    }
                }
                options()
            } label: {
                Image(systemName: "plus")
                    .font(.jazSystem(22, weight: .regular))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: InputSurface.compactRowHeight)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuOrder(.fixed)
            .accessibilityLabel(offersPlan ? "Composer options" : "Attach")

            TextField(placeholder, text: $text, axis: .vertical)
                .font(.jazSystem(16))
                .foregroundStyle(JazTheme.ink)
                .accessibilityLabel(placeholder)
                .textInputAutocapitalization(.sentences)
                .focused(focus)
                .disabled(fieldDisabled)
                .lineLimit(1...(verticalSizeClass == .compact ? 2 : 6))
                .padding(.horizontal, 4)
                .padding(.vertical, 9)
                .frame(minHeight: InputSurface.compactRowHeight)

            ComposerRecordButton {
                focus.wrappedValue = false
                onRecord()
            }
            .disabled(micDisabled)
            primaryButton
        }
    }

    @ViewBuilder private var primaryButton: some View {
        switch action {
        case .none: EmptyView()
        case let .stop(stopping, stop):
            button(stopping ? "ellipsis" : "square.fill", size: 12, action: stop)
                .disabled(stopping)
                .accessibilityLabel(stopping ? "Stopping" : "Stop")
        case let .voice(enabled, start):
            button("waveform", size: 18, action: start)
                .disabled(micDisabled || !enabled)
                .accessibilityLabel("Voice mode")
        case let .send(enabled, failed, queue, send):
            button("arrow.up", size: 19, fill: .blue, ink: .white, action: send)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
                .accessibilityHint(failed ? "Retry or remove the file that did not upload" : "")
                .sensoryFeedback(.impact(weight: .light), trigger: submissions)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send message")
                .contextMenu {
                    if let queue { Button("Add to queue", systemImage: "text.badge.plus", action: queue) }
                }
        }
    }

    private func button(_ icon: String, size: CGFloat, fill: Color = JazTheme.ink,
                        ink: Color = JazTheme.bg, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.jazSystem(size, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 34, height: 34)
                .background(Circle().fill(fill))
                .frame(width: 44, height: InputSurface.compactRowHeight)
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}
