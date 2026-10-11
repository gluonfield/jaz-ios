import SwiftUI
import UIKit

extension EnvironmentValues {
    // Child text views must yield long press to the message menu, while readers stay selectable.
    @Entry var messageTextSelectionEnabled = true
}

extension View {
    func messageTextSelection() -> some View {
        modifier(MessageTextSelectionModifier())
    }

    func messageContextMenu(text: String, isUser: Bool = false) -> some View {
        modifier(MessageContextMenuModifier(text: text, isUser: isUser))
    }
}

private struct MessageTextSelectionModifier: ViewModifier {
    @Environment(\.messageTextSelectionEnabled) private var enabled

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.textSelection(.enabled)
        } else {
            content.textSelection(.disabled)
        }
    }
}

private struct MessageSelection: Identifiable {
    let id = UUID()
    let text: String
}

private struct MessageContextMenuModifier: ViewModifier {
    @Environment(\.self) private var inheritedEnvironment
    @Environment(ToastStore.self) private var toastStore
    @State private var selection: MessageSelection?
    @State private var messageWidth: CGFloat = 0

    var text: String
    var isUser: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content
        } else {
            content
                .environment(\.messageTextSelectionEnabled, false)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.size.width
                } action: { width in
                    messageWidth = width
                }
                .contentShape(.interaction, RoundedRectangle(cornerRadius: JazTheme.radiusCard))
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: JazTheme.radiusCard))
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        copy(text)
                    }
                    Button("Select Text", systemImage: "text.cursor") {
                        selection = MessageSelection(text: text)
                    }
                    ShareLink(item: text) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                } preview: {
                    previewText
                        .environment(\.messageTextSelectionEnabled, false)
                        .environment(\.self, inheritedEnvironment)
                        .frame(width: messageWidth > 0 ? min(messageWidth, 360) : 320)
                        .padding(isUser ? 0 : 12)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxHeight: 360, alignment: .topLeading)
                        .clipped()
                        .background(isUser ? JazTheme.surface2 : JazTheme.bg)
                        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard))
                }
                .accessibilityAction(named: "Copy") {
                    copy(text)
                }
                .accessibilityAction(named: "Select Text") {
                    selection = MessageSelection(text: text)
                }
                .sheet(item: $selection) { selected in
                    NavigationStack {
                        SelectableMessageText(text: selected.text)
                            .navigationTitle("Select Text")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("Copy All") {
                                        copy(selected.text)
                                    }
                                }
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") {
                                        selection = nil
                                    }
                                }
                            }
                    }
                    .presentationDragIndicator(.visible)
                }
        }
    }

    @ViewBuilder
    private var previewText: some View {
        if isUser {
            MentionText(text: text, fontSize: 16)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        } else {
            BoundedMarkdownText(text: text)
        }
    }

    private func copy(_ value: String) {
        UIPasteboard.general.string = value
        toastStore.show("Copied message", style: .success)
    }
}

private struct SelectableMessageText: UIViewRepresentable {
    var text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        view.accessibilityLabel = "Message text"
        return view
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// Setting the text again clears the reader's selection, so it is set only
    /// when the message itself changes. The message opens fully selected, its
    /// handles ready to narrow to the part wanted.
    func updateUIView(_ view: UITextView, context: Context) {
        guard context.coordinator.text != text else { return }
        context.coordinator.text = text
        view.attributedText = MessageSelectionText.attributed(text)
        DispatchQueue.main.async {
            guard view.window != nil, view.becomeFirstResponder() else { return }
            view.selectedRange = NSRange(location: 0, length: view.attributedText.length)
        }
    }

    final class Coordinator {
        var text: String?
    }
}

/// A message as text to select from: its inline markdown drawn rather than
/// spelled out, so a selection copies what the reader sees, without the
/// asterisks, backticks and link syntax.
enum MessageSelectionText {
    static func attributed(
        _ markdown: String,
        font: UIFont = .preferredFont(forTextStyle: .body),
        color: UIColor = UIColor(JazTheme.ink)
    ) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return NSAttributedString(string: markdown, attributes: [.font: font, .foregroundColor: color])
        }
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var runFont = intent.contains(.code)
                ? UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular)
                : font
            var traits: UIFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) {
                traits.insert(.traitBold)
            }
            if intent.contains(.emphasized) {
                traits.insert(.traitItalic)
            }
            if !traits.isEmpty, let descriptor = runFont.fontDescriptor.withSymbolicTraits(traits) {
                runFont = UIFont(descriptor: descriptor, size: runFont.pointSize)
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: runFont, .foregroundColor: color]
            if let link = run.link {
                attributes[.link] = link
            }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return result
    }
}
