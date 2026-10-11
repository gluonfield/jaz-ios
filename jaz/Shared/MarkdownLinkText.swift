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

/// The icon before a web link or file reference, drawn alike by the flow
/// layout and by selectable text. Lengths are fractions of the font size.
enum LinkIconStyle {
    /// A symbol glyph's size within the icon's square.
    static let symbolScale: CGFloat = 0.82
    /// How far the icon's bottom sits below the text baseline.
    static let baselineDrop: CGFloat = 0.1
    /// The gap between the icon and its label.
    static let spacing: CGFloat = 0.24
    static let cornerRadius: CGFloat = 2
    static let borderOpacity: Double = 0.1
    static let fileOpacity: Double = 0.66
}

struct MarkdownLinkText: View {
    var text: AttributedString
    var url: URL
    var fontSize: CGFloat

    var body: some View {
        Link(destination: url) {
            HStack(alignment: .firstTextBaseline, spacing: fontSize * LinkIconStyle.spacing) {
                Group {
                    if FileReferenceParser.reference(from: url) != nil {
                        Image(systemName: "doc.text")
                            .font(.system(size: fontSize * LinkIconStyle.symbolScale))
                            .foregroundStyle(JazTheme.primary.opacity(LinkIconStyle.fileOpacity))
                            .accessibilityHidden(true)
                    } else {
                        FaviconView(url: url, size: fontSize)
                    }
                }
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    dimensions[.bottom] - fontSize * LinkIconStyle.baselineDrop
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
