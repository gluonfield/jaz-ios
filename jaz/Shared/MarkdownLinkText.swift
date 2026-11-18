import SwiftUI
import UIKit

/// A complete link remains one flow item, even when its label has mixed styling.
struct MarkdownLinkSegment {
    var text: AttributedString
    var url: URL?

    static func parse(_ attributed: AttributedString) -> [MarkdownLinkSegment] {
        var segments: [MarkdownLinkSegment] = []
        var previousSourcePosition: AttributedString.MarkdownSourcePosition?
        for run in attributed.runs {
            let url = run.link.flatMap { LinkIcon($0) == nil ? nil : $0 }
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
}

/// What a link shows before its label: a badge for a PDF, a page for any
/// other file, or the site's favicon. Other links have no icon.
enum LinkIcon: Equatable {
    case pdf
    case file
    case site

    init?(_ url: URL) {
        if let file = FileReferenceParser.reference(from: url) {
            self = DocumentFileResolver.isPDF(file.path) ? .pdf : .file
        } else if FaviconSource.host(for: url) != nil {
            self = .site
        } else {
            return nil
        }
    }

    /// A file has no favicon to say it is a link, so its name is underlined.
    var underlinesLabel: Bool {
        self != .site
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
    static let fileUnderline = JazTheme.ink3
}

/// The red tag reading PDF that marks a link to a PDF, as mail and file
/// apps mark one. Drawn at the size it shows, with the theme's red.
enum PDFBadge {
    static func image(height: CGFloat, traits: UITraitCollection) -> UIImage {
        let label = NSAttributedString(string: "PDF", attributes: [
            .font: UIFont.systemFont(ofSize: height * 0.5, weight: .heavy),
            .foregroundColor: UIColor.white,
        ])
        let text = label.size()
        let size = CGSize(width: ceil(text.width + height * 0.46), height: height)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(JazTheme.danger).resolvedColor(with: traits).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height * 0.22).fill()
            label.draw(at: CGPoint(x: (size.width - text.width) / 2, y: (size.height - text.height) / 2))
        }
    }
}

struct MarkdownLinkText: View {
    var text: AttributedString
    var url: URL
    var fontSize: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    private var icon: LinkIcon? {
        LinkIcon(url)
    }

    var body: some View {
        Link(destination: url) {
            HStack(alignment: .firstTextBaseline, spacing: fontSize * LinkIconStyle.spacing) {
                Group {
                    switch icon {
                    case .pdf:
                        Image(uiImage: PDFBadge.image(
                            height: fontSize * LinkIconStyle.symbolScale,
                            traits: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
                        ))
                        .accessibilityHidden(true)
                    case .file:
                        Image(systemName: "doc.text")
                            .font(.system(size: fontSize * LinkIconStyle.symbolScale))
                            .foregroundStyle(JazTheme.primary.opacity(LinkIconStyle.fileOpacity))
                            .accessibilityHidden(true)
                    case .site, nil:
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
        if icon?.underlinesLabel == true {
            label.underlineStyle = Text.LineStyle(pattern: .solid, color: LinkIconStyle.fileUnderline)
        }
        return label
    }
}
