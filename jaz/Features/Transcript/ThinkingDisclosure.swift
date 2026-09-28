import SwiftUI

/// A reasoning block's collapsed label and expandable remainder. Codex
/// reasoning summaries open with a bold step title (`**Checking the page**`),
/// which names the row better than a generic "Thought".
nonisolated struct ThoughtSummary: Equatable, Sendable {
    var title: String?
    var body: String

    init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLineEnd = trimmed.firstIndex(of: "\n") ?? trimmed.endIndex
        let firstLine = trimmed[..<firstLineEnd].trimmingCharacters(in: .whitespaces)
        if firstLine.count > 4,
           firstLine.hasPrefix("**"),
           firstLine.hasSuffix("**") {
            let inner = firstLine.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
            if !inner.isEmpty, !inner.contains("**") {
                title = inner
                body = trimmed[firstLineEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
        }
        title = nil
        body = trimmed
    }

    var isEmpty: Bool {
        title == nil && body.isEmpty
    }
}

struct ThinkingDisclosure: View {
    var text: String
    var pending = false
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 13
    @State private var open = false

    var body: some View {
        let summary = ThoughtSummary(text)
        let expandable = !summary.body.isEmpty
        let effectiveOpen = (open || containsFindQuery(summary.body, highlight: findHighlight)) && expandable
        if !summary.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if expandable {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            open = !effectiveOpen
                        }
                    } label: {
                        label(summary, chevronOpen: effectiveOpen)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(effectiveOpen ? "Expanded" : "Collapsed")
                } else {
                    label(summary, chevronOpen: nil)
                        .accessibilityElement(children: .combine)
                }

                if effectiveOpen {
                    BoundedMarkdownText(
                        text: summary.body,
                        fontSize: 13,
                        findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                            in: summary.title ?? "",
                            highlight: findHighlight
                        )),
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

    private func label(_ summary: ThoughtSummary, chevronOpen: Bool?) -> some View {
        HStack(spacing: 6) {
            Text(labelText(summary))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .liveShimmer(active: pending)
            if let chevronOpen {
                Image(systemName: "chevron.right")
                    .font(.jazSystem(10, weight: .semibold))
                    .rotationEffect(.degrees(chevronOpen ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(JazTheme.ink3)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// The title precedes the body in the thought's searchable text, so find
    /// highlights it first and the body continues the occurrence count.
    private func labelText(_ summary: ThoughtSummary) -> AttributedString {
        if !pending, let title = summary.title {
            return highlightedInlineText(title, font: JazFont.ui(labelSize), color: JazTheme.ink3, findHighlight: findHighlight)
        }
        var label = AttributedString(pending ? "Thinking" : "Thought")
        label.font = JazFont.ui(labelSize)
        return label
    }
}
