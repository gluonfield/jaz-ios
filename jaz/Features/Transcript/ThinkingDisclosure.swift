import SwiftUI

/// A reasoning block as desktop's `ThinkingBlock`: "Thinking" while it is
/// under way, else "Thought", opening onto the whole text.
struct ThinkingDisclosure: View {
    var text: String
    var pending = false
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false

    var body: some View {
        let thought = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveOpen = open || (findHighlight.map { MarkdownFindSource.count(in: thought, query: $0.matcher) > 0 } ?? false)
        if !thought.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        open = !effectiveOpen
                    }
                } label: {
                    ActivityRowLabel(
                        icon: .scrollText,
                        title: pending ? "Thinking" : "Thought",
                        shimmers: pending,
                        expandable: true,
                        open: effectiveOpen
                    )
                }
                .buttonStyle(.plain)
                .accessibilityValue(effectiveOpen ? "Expanded" : "Collapsed")

                if effectiveOpen {
                    BoundedMarkdownText(
                        text: thought,
                        fontSize: 13,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    .padding(.vertical, 2)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(JazTheme.border.opacity(0.75))
                            .frame(width: 1)
                    }
                    .padding(.bottom, 6)
                    .transition(.opacity)
                }
            }
        }
    }
}
