import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The whole message a selectable text belongs to, offered as Copy Message
    /// beside the edit menu's Copy.
    @Entry var messageText: String?
}

/// Transcript text the reader selects in place, as in Safari or the Claude
/// and ChatGPT apps: a long press selects a word with handles to extend, and
/// the edit menu copies, shares or looks it up. Links open through the
/// transcript's handler, or the surrounding `openURL` action as a SwiftUI
/// link would; web links and files keep their icon.
struct SelectableText: UIViewRepresentable {
    var text: AttributedString
    var lineSpacing: CGFloat = 4
    var alignment: TextAlignment = .leading
    /// Takes only the width its lines need, as a message bubble does.
    var hugsContent = false
    var openURL: (URL) -> Bool = { _ in false }

    @Environment(\.messageText) private var messageText
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var environmentOpenURL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let view = TranscriptTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.linkTextAttributes = [:]
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.openURL = { [openURL, environmentOpenURL] url in
            if !openURL(url) {
                environmentOpenURL(url)
            }
        }
        coordinator.messageText = messageText
        coordinator.render(
            Coordinator.Content(text: text, lineSpacing: lineSpacing, alignment: alignment, colorScheme: colorScheme),
            in: view
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let available = proposal.width ?? .greatestFiniteMagnitude
        guard available > 0 else { return nil }
        let bounds = CGSize(width: available, height: .greatestFiniteMagnitude)
        var width = available
        if hugsContent || !available.isFinite {
            let used = uiView.attributedText.boundingRect(
                with: bounds,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).width
            width = min(available, ceil(used))
        }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        struct Content: Equatable {
            var text: AttributedString
            var lineSpacing: CGFloat
            var alignment: TextAlignment
            var colorScheme: ColorScheme
        }

        var openURL: (URL) -> Void = { _ in }
        var messageText: String?
        private var content: Content?
        private weak var view: UITextView?

        /// Setting the text clears the reader's selection, so it is set only
        /// when the content itself changes.
        func render(_ next: Content, in view: UITextView) {
            self.view = view
            guard next != content else { return }
            content = next
            draw()
        }

        private func draw() {
            guard let content, let view else { return }
            var pending: [URL] = []
            view.attributedText = SelectableTextRendering.attributedString(
                content.text,
                lineSpacing: content.lineSpacing,
                alignment: content.alignment,
                traits: view.traitCollection
            ) { url in
                pending.append(url)
            }
            for url in pending {
                Task { @MainActor [weak self] in
                    _ = await FaviconCache.shared.image(for: url)
                    self?.draw()
                }
            }
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content else { return defaultAction }
            return UIAction { [openURL] _ in
                openURL(url)
            }
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard let messageText, !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let copyMessage = UIAction(title: "Copy Message", image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = messageText
            }
            var children = suggestedActions
            children.insert(copyMessage, at: min(1, children.count))
            return UIMenu(children: children)
        }
    }
}

/// Copies the selection as the text the reader sees: link icons are pictures,
/// not characters to paste.
private final class TranscriptTextView: UITextView {
    override func copy(_ sender: Any?) {
        let selection = attributedText.attributedSubstring(from: selectedRange)
        UIPasteboard.general.string = SelectableTextRendering.plainText(selection)
    }
}

/// Draws the transcript's styled text for UIKit: the fonts its styles carry,
/// its colours, and an icon before each web link or file reference.
enum SelectableTextRendering {
    /// Marks a link icon and the space after it, which copying leaves out.
    private static let linkIconKey = NSAttributedString.Key("jaz.linkIcon")

    static func plainText(_ text: NSAttributedString) -> String {
        let result = NSMutableAttributedString(attributedString: text)
        result.enumerateAttribute(linkIconKey, in: NSRange(location: 0, length: result.length), options: .reverse) { value, range, _ in
            if value != nil {
                result.deleteCharacters(in: range)
            }
        }
        return result.string
    }

    static func attributedString(
        _ text: AttributedString,
        lineSpacing: CGFloat,
        alignment: TextAlignment,
        traits: UITraitCollection,
        missingFavicon: (URL) -> Void = { _ in }
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.alignment = switch alignment {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        }
        let result = NSMutableAttributedString()
        var previousLink: URL?
        var previousSourcePosition: AttributedString.MarkdownSourcePosition?
        for run in text.runs {
            let font = run.uiKit.font ?? JazFont.uiFont(16)
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .paragraphStyle: paragraph,
                .foregroundColor: resolved(run.swiftUI.foregroundColor ?? JazTheme.ink, traits),
            ]
            if let background = run.swiftUI.backgroundColor {
                attributes[.backgroundColor] = resolved(background, traits)
            }
            if run.swiftUI.strikethroughStyle != nil {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = run.link {
                attributes[.link] = link
                let startsLink = link != previousLink || run.markdownSourcePosition != previousSourcePosition
                if startsLink, MarkdownLinkSegment.isDecorated(link) {
                    result.append(icon(for: link, font: font, traits: traits, attributes: attributes, missingFavicon: missingFavicon))
                }
            }
            previousLink = run.link
            previousSourcePosition = run.markdownSourcePosition
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return result
    }

    /// The icon desktop and the transcript put before a link: the site's
    /// favicon, a globe while it loads, or a document for a file.
    private static func icon(
        for url: URL,
        font: UIFont,
        traits: UITraitCollection,
        attributes: [NSAttributedString.Key: Any],
        missingFavicon: (URL) -> Void
    ) -> NSAttributedString {
        let size = font.pointSize / JazFont.scale
        let image: UIImage?
        if FileReferenceParser.reference(from: url) != nil {
            image = symbol("doc.text", size: size, color: resolved(JazTheme.primary, traits).withAlphaComponent(0.66))
        } else if let favicon = FaviconCache.shared.cachedImage(for: url) {
            image = favicon.map { chip($0, size: size, traits: traits) }
                ?? symbol("globe", size: size, color: resolved(JazTheme.ink3, traits))
        } else {
            missingFavicon(url)
            image = symbol("globe", size: size, color: resolved(JazTheme.ink3, traits))
        }
        guard let image else { return NSAttributedString() }
        let attachment = NSTextAttachment(image: image)
        attachment.bounds = CGRect(x: 0, y: -size * 0.1, width: size, height: size)
        let icon = NSMutableAttributedString(attachment: attachment)
        icon.append(NSAttributedString(string: "\u{2009}"))
        var iconAttributes = attributes
        iconAttributes[.backgroundColor] = nil
        iconAttributes[linkIconKey] = true
        icon.addAttributes(iconAttributes, range: NSRange(location: 0, length: icon.length))
        return icon
    }

    private static func symbol(_ name: String, size: CGFloat, color: UIColor) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.82))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    private static func chip(_ favicon: UIImage, size: CGFloat, traits: UITraitCollection) -> UIImage {
        let border = (traits.userInterfaceStyle == .dark ? UIColor.white : .black).withAlphaComponent(0.1)
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            let shape = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2)
            shape.addClip()
            favicon.draw(in: rect)
            border.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
    }

    private static func resolved(_ color: Color, _ traits: UITraitCollection) -> UIColor {
        UIColor(color).resolvedColor(with: traits)
    }
}
