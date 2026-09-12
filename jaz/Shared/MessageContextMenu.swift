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
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        view.accessibilityLabel = "Message text"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text {
            view.text = text
        }
    }
}
