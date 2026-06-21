import SwiftUI
import UIKit

struct ToastHost: View {
    @Environment(ToastStore.self) private var toastStore

    var body: some View {
        VStack(spacing: 8) {
            ForEach(toastStore.toasts) { toast in
                ToastCard(toast: toast) {
                    toastStore.dismiss(toast.id)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(.easeOut(duration: 0.18), value: toastStore.toasts)
    }
}

private struct ToastCard: View {
    var toast: AppToast
    var onDismiss: () -> Void

    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(accent)
                .frame(width: 8, height: 8)
                .padding(.top, 8)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(accent)
                    if let context = toast.context, !context.isEmpty {
                        Text(context)
                            .font(JazFont.mono(11))
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Text(toast.message)
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                Button {
                    UIPasteboard.general.string = toast.message
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(copied ? JazTheme.ok : JazTheme.ink3)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel(copied ? "Copied notification" : "Copy notification")

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Dismiss notification")
            }
            .padding(.top, -2)
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
                .shadow(color: .black.opacity(0.10), radius: 18, x: 0, y: 8)
                .shadow(color: .black.opacity(0.05), radius: 2, x: 0, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(border, lineWidth: 0.75)
        )
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch toast.style {
        case .info: "Notice"
        case .success: "Done"
        case .danger: "Error"
        }
    }

    private var accent: Color {
        switch toast.style {
        case .info: JazTheme.primary
        case .success: JazTheme.ok
        case .danger: JazTheme.danger
        }
    }

    private var border: Color {
        switch toast.style {
        case .info: JazTheme.primary.opacity(0.24)
        case .success: JazTheme.ok.opacity(0.24)
        case .danger: JazTheme.danger.opacity(0.30)
        }
    }
}
