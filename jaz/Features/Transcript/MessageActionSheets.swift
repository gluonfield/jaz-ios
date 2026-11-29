import SwiftUI
import UIKit

struct MessageSelectionSheet: View {
    var text: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MessageSelectionText(text: text)
                .navigationTitle("Select Text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }
}

struct MessageSelectionText: UIViewRepresentable {
    var text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = .label
        view.backgroundColor = .systemBackground
        view.textContainerInset = UIEdgeInsets(top: 14, left: 16, bottom: 20, right: 16)
        view.accessibilityIdentifier = "message-selection-text"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}

struct MessageEmojiSheet: View {
    var onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var emoji = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                MessageEmojiField(emoji: $emoji)
                    .frame(height: 56)
                    .padding(.horizontal, 12)
                    .background(JazTheme.surface2, in: RoundedRectangle(cornerRadius: 14))
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("Add Reaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("React") {
                        onPick(emoji)
                        dismiss()
                    }
                    .disabled(!Self.isEmoji(emoji))
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    static func isEmoji(_ value: String) -> Bool {
        guard value.count == 1, value.utf8.count <= 64 else { return false }
        let scalars = value.unicodeScalars
        return scalars.contains { $0.properties.isEmojiPresentation }
            || (scalars.contains { $0.properties.isEmoji } && scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 })
    }
}

private struct MessageEmojiField: UIViewRepresentable {
    @Binding var emoji: String

    func makeUIView(context: Context) -> UITextField {
        let field = EmojiTextField()
        field.placeholder = "Choose an emoji"
        field.accessibilityLabel = "Emoji"
        field.font = .preferredFont(forTextStyle: .title2)
        field.adjustsFontForContentSizeCategory = true
        field.textAlignment = .center
        field.addAction(UIAction { [weak field] _ in
            let value = field?.text ?? ""
            let selected = value.last.map(String.init) ?? ""
            field?.text = selected
            emoji = selected
        }, for: .editingChanged)
        return field
    }

    func updateUIView(_ view: UITextField, context: Context) {
        if view.text != emoji { view.text = emoji }
    }

    private final class EmojiTextField: UITextField {
        override var textInputContextIdentifier: String? { "message-reaction-emoji" }

        override var textInputMode: UITextInputMode? {
            UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                DispatchQueue.main.async { [weak self] in
                    if self?.window != nil { self?.becomeFirstResponder() }
                }
            }
        }
    }
}
