import SwiftUI

/// A complete link remains one flow item, even when its label has mixed styling.
struct MarkdownLinkSegment {
    var text: AttributedString
    var url: URL?

    static func parse(_ attributed: AttributedString) -> [MarkdownLinkSegment] {
        var segments: [MarkdownLinkSegment] = []
        var previousSourcePosition: AttributedString.MarkdownSourcePosition?
        for run in attributed.runs {
            let url = run.link.flatMap { isDecorated($0) ? $0 : nil }
            let text = AttributedString(attributed[run.range])
            if !segments.isEmpty,
               segments.last?.url == url,
               url == nil || previousSourcePosition == run.markdownSourcePosition {
                segments[segments.count - 1].text += text
            } else {
                segments.append(MarkdownLinkSegment(text: text, url: url))
            }
            previousSourcePosition = run.markdownSourcePosition
        }
        return segments
    }

    static func isDecorated(_ url: URL) -> Bool {
        FaviconSource.host(for: url) != nil || FileReferenceParser.reference(from: url) != nil
    }
}

struct MarkdownLinkText: View {
    var text: AttributedString
    var url: URL
    var fontSize: CGFloat

    var body: some View {
        Link(destination: url) {
            HStack(alignment: .firstTextBaseline, spacing: fontSize * 0.24) {
                Group {
                    if FileReferenceParser.reference(from: url) != nil {
                        Image(systemName: "doc.text")
                            .font(.system(size: fontSize * 0.82))
                            .foregroundStyle(JazTheme.primary.opacity(0.66))
                            .accessibilityHidden(true)
                    } else {
                        FaviconView(url: url, size: fontSize)
                    }
                }
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    dimensions[.bottom] - fontSize * 0.1
                }
                Text(label)
                    .lineSpacing(4)
            }
        }
        .buttonStyle(.plain)
    }

    private var label: AttributedString {
        var label = text
        label.link = nil
        return label
    }
}
