import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The whole message a selectable text belongs to, offered as Copy Message
    /// beside the edit menu's Copy.
    @Entry var messageText: String?
}

/// Transcript text the reader selects in place, as in Safari or the Claude
/// and ChatGPT apps: a long press selects a word with handles to extend, and
/// the edit menu copies, shares or looks it up. Links go to the surrounding
/// `openURL` action, as a SwiftUI link's do, and web links and files keep
/// their icon. It takes the width its lines need.
struct SelectableText: UIViewRepresentable {
    var text: AttributedString
    var lineSpacing: CGFloat = 4
    var alignment: TextAlignment = .leading

    @Environment(\.messageText) private var messageText
    @Environment(\.inlineMessageSelection) private var inlineSelection
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.streamReveal) private var reveal

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> TranscriptTextView {
        let view = TranscriptTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.linkTextAttributes = [:]
        view.delegate = context.coordinator
        view.inlineSelection = inlineSelection
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: TranscriptTextView, context: Context) {
        view.inlineSelection = inlineSelection
        let coordinator = context.coordinator
        coordinator.openURL = openURL
        coordinator.messageText = messageText
        coordinator.render(
            Coordinator.Content(text: text, lineSpacing: lineSpacing, alignment: alignment, colorScheme: colorScheme),
            revealing: reveal,
            in: view
        )
    }

    /// Any width between the longest line and the width offered breaks the
    /// lines in the same places, so the text takes its longest line's width;
    /// the extra point absorbs rounding between the two measurements.
    ///
    /// Stacks ask the same widths many times per layout pass, so each answer
    /// is kept until the text changes.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TranscriptTextView, context: Context) -> CGSize? {
        let limit = proposal.width ?? .greatestFiniteMagnitude
        guard limit > 0 else { return nil }
        if let size = context.coordinator.sizes[limit] {
            return size
        }
        let longestLine = uiView.attributedText.boundingRect(
            with: CGSize(width: limit, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).width
        let width = min(limit, ceil(longestLine) + 1)
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let size = CGSize(width: width, height: ceil(height))
        context.coordinator.sizes[limit] = size
        return size
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        struct Content: Equatable {
            var text: AttributedString
            var lineSpacing: CGFloat
            var alignment: TextAlignment
            var colorScheme: ColorScheme
        }

        var openURL = OpenURLAction { _ in .systemAction }
        var messageText: String?
        /// Sizes measured for the drawn text, by the width offered.
        var sizes: [CGFloat: CGSize] = [:]
        private var content: Content?
        private weak var view: UITextView?
        private let fade = TextRevealFade()
        /// How the reply was arriving when the text last changed. The change
        /// that ends a reply brings its last words, which arrive as the
        /// rest did.
        private var lastReveal: StreamReveal?

        /// Setting the text clears the reader's selection, so it is set only
        /// when the content itself changes. Under a streaming reply, what the
        /// change adds after the text already drawn fades in.
        func render(_ next: Content, revealing reveal: StreamReveal?, in view: UITextView) {
            self.view = view
            guard next != content else { return }
            content = next
            let arriving = reveal ?? lastReveal
            lastReveal = reveal
            if let added = draw(), let arriving {
                fade.reveal(added, as: arriving, in: view)
            }
        }

        /// Sets the text view's text and answers what that added after the
        /// text already drawn, when adding is all it did. Words still fading
        /// in carry on where the text before them is unchanged.
        @discardableResult
        private func draw() -> NSRange? {
            guard let content, let view else { return nil }
            var pending: [URL] = []
            let text = SelectableTextRendering.attributedString(
                content.text,
                lineSpacing: content.lineSpacing,
                alignment: content.alignment,
                traits: view.traitCollection
            ) { url in
                pending.append(url)
            }
            let shown = view.attributedText.string
            let unchanged = shown.commonPrefix(with: text.string, options: .literal).utf16.count
            sizes = [:]
            view.attributedText = text
            fade.carryOn(through: unchanged)
            for url in pending {
                Task { @MainActor [weak self] in
                    _ = await FaviconCache.shared.image(for: url)
                    self?.draw()
                }
            }
            guard unchanged == shown.utf16.count, text.length > unchanged else { return nil }
            return NSRange(location: unchanged, length: text.length - unchanged)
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
final class TranscriptTextView: UITextView {
    var inlineSelection = true {
        didSet {
            if oldValue != inlineSelection { updateSelectionGestures() }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateSelectionGestures()
    }

    private func updateSelectionGestures() {
        for gesture in gestureRecognizers ?? [] where gesture is UILongPressGestureRecognizer {
            gesture.isEnabled = inlineSelection
        }
    }

    override func copy(_ sender: Any?) {
        let selection = attributedText.attributedSubstring(from: selectedRange)
        UIPasteboard.general.string = SelectableTextRendering.plainText(selection)
    }
}

/// Draws the transcript's styled text for UIKit: the fonts and colours its
/// styles carry, and an icon before each web link or file reference.
enum SelectableTextRendering {
    /// Marks a link icon and the gap after it, which copying leaves out.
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
        missingFavicon: (URL) -> Void
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.alignment = switch alignment {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        }
        let result = NSMutableAttributedString()
        for segment in MarkdownLinkSegment.parse(text) {
            let linkIcon = segment.url.flatMap(LinkIcon.init)
            for (index, run) in segment.text.runs.enumerated() {
                let runAttributes = attributes(of: run, paragraph: paragraph, traits: traits)
                if index == 0, let url = segment.url, let linkIcon {
                    result.append(icon(linkIcon, for: url, attributes: runAttributes, traits: traits, missingFavicon: missingFavicon))
                }
                result.append(NSAttributedString(string: String(segment.text[run.range].characters), attributes: runAttributes))
            }
        }
        return result
    }

    private static func attributes(
        of run: AttributedString.Runs.Run,
        paragraph: NSParagraphStyle,
        traits: UITraitCollection
    ) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: run.uiKit.font ?? JazFont.uiFont(16),
            .paragraphStyle: paragraph,
            .foregroundColor: resolved(run.swiftUI.foregroundColor ?? JazTheme.ink, traits),
        ]
        if let background = run.swiftUI.backgroundColor {
            attributes[.backgroundColor] = resolved(background, traits)
        }
        if run.swiftUI.strikethroughStyle != nil {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        // SwiftUI's line style hides its colour, so the underline comes from
        // the UIKit copy the text carries.
        if let underline = run.uiKit.underlineStyle {
            attributes[.underlineStyle] = underline.rawValue
        }
        if let underlineColor = run.uiKit.underlineColor {
            attributes[.underlineColor] = underlineColor.resolvedColor(with: traits)
        }
        if let link = run.link {
            attributes[.link] = link
        }
        return attributes
    }

    /// The site's favicon, a globe while it loads, a badge for a PDF or a
    /// document for any other file, followed by the gap before the label.
    private static func icon(
        _ kind: LinkIcon,
        for url: URL,
        attributes: [NSAttributedString.Key: Any],
        traits: UITraitCollection,
        missingFavicon: (URL) -> Void
    ) -> NSAttributedString {
        let font = attributes[.font] as? UIFont ?? JazFont.uiFont(16)
        let size = font.pointSize / JazFont.scale
        let image: UIImage?
        var frame = CGSize(width: size, height: size)
        switch kind {
        case .pdf:
            let badge = PDFBadge.image(height: size * LinkIconStyle.symbolScale, traits: traits)
            image = badge
            frame = badge.size
        case .file:
            let color = resolved(JazTheme.primary, traits).withAlphaComponent(LinkIconStyle.fileOpacity)
            image = symbol("doc.text", size: size, color: color)
        case .site:
            let globe = symbol("globe", size: size, color: resolved(JazTheme.ink3, traits))
            if let favicon = FaviconCache.shared.cachedImage(for: url) {
                image = favicon.map { chip($0, size: size, traits: traits) } ?? globe
            } else {
                missingFavicon(url)
                image = globe
            }
        }
        guard let image else { return NSAttributedString() }
        let picture = NSTextAttachment(image: image)
        picture.bounds = CGRect(origin: CGPoint(x: 0, y: -size * LinkIconStyle.baselineDrop), size: frame)
        let gap = NSTextAttachment()
        gap.bounds = CGRect(x: 0, y: 0, width: size * LinkIconStyle.spacing, height: 0)
        let icon = NSMutableAttributedString(attachment: picture)
        icon.append(NSAttributedString(attachment: gap))
        // The icon keeps only the label's layout: decoration belongs to the
        // label, and linked attachments make UIKit throw while lifting a link
        // or text selection.
        var iconAttributes = attributes.filter { $0.key == .font || $0.key == .paragraphStyle }
        iconAttributes[linkIconKey] = true
        icon.addAttributes(iconAttributes, range: NSRange(location: 0, length: icon.length))
        return icon
    }

    private static func symbol(_ name: String, size: CGFloat, color: UIColor) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * LinkIconStyle.symbolScale))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    private static func chip(_ favicon: UIImage, size: CGFloat, traits: UITraitCollection) -> UIImage {
        let border = (traits.userInterfaceStyle == .dark ? UIColor.white : .black)
            .withAlphaComponent(LinkIconStyle.borderOpacity)
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            let shape = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: LinkIconStyle.cornerRadius)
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
