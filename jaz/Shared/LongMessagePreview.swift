import SwiftUI

extension EnvironmentValues {
    @Entry var readsFullMarkdown = false
    @Entry var leaveMarkdownReader: MarkdownReaderHandoff?
}

/// The presenter dismisses the reader before handling file and web links.
/// Its identity stays stable across updates to the presenting transcript.
struct MarkdownReaderHandoff: Equatable {
    let id: UUID
    let perform: (@escaping () -> Void) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}

/// A bounded excerpt sits in the transcript's scroll view. Opening it gives
/// the full content a viewport of its own without competing drag gestures.
struct LongMessagePreview<Reader: View>: View {
    var label = "Read full message"
    var excerpt: String
    var fontSize: CGFloat = 16
    var findExcerpt: FindExcerpt?
    @ViewBuilder var reader: () -> Reader

    private struct Presentation: Identifiable {
        let id = UUID()
        let reader: Reader
    }

    @State private var presentation: Presentation?
    @State private var handoff: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let findExcerpt {
                FindExcerptText(excerpt: findExcerpt, fontSize: fontSize)
            } else {
                SelectableText(text: MentionText.attributed(excerpt, fontSize: fontSize))
            }
            Button {
                presentation = Presentation(reader: reader())
            } label: {
                Label(label, systemImage: "arrow.up.right.square")
                    .font(JazFont.ui(14, weight: .semibold))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(JazTheme.primary)
        }
        .sheet(item: $presentation, onDismiss: finishHandoff) { presentation in
            presentation.reader
                .environment(\.leaveMarkdownReader, MarkdownReaderHandoff(id: presentation.id) { action in
                    handoff = action
                    self.presentation = nil
                })
        }
    }

    private func finishHandoff() {
        let action = handoff
        handoff = nil
        action?()
    }

}

struct MarkdownReaderSheet<Content: View>: View {
    var title = "Message"
    var source: String
    var startsAtBottom = false
    var axes: Axis.Set = .vertical
    @ViewBuilder var content: Content

    @Environment(\.dismiss) private var dismiss
    @State private var selectsSource = false

    var body: some View {
        NavigationStack {
            ScrollView(axes) {
                content
                    .padding(16)
                    .frame(maxWidth: axes.contains(.horizontal) ? nil : 760)
                    .frame(maxWidth: .infinity, alignment: axes.contains(.horizontal) ? .leading : .center)
            }
            .defaultScrollAnchor(startsAtBottom ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(startsAtBottom ? .bottom : nil, for: .sizeChanges)
            .accessibilityIdentifier("full-markdown-reader")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Select Text") { selectsSource = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $selectsSource) {
                MessageSelectionSheet(text: source)
            }
        }
        .environment(\.readsFullMarkdown, true)
        .environment(\.inlineMessageSelection, true)
        .environment(\.streamReveal, nil)
        .environment(\.messageText, source)
    }
}
