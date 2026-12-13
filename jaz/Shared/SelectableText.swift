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
    @Environment(\.threadFindScroll) private var findScroll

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
        view.findScroll = findScroll
        let coordinator = context.coordinator
        coordinator.openURL = openURL
        coordinator.messageText = messageText
        coordinator.render(
            Coordinator.Content(text: text, lineSpacing: lineSpacing, alignment: alignment, colorScheme: colorScheme),
            revealing: reveal,
            in: view
        )
    }

    static func dismantleUIView(_ view: TranscriptTextView, coordinator: Coordinator) {
        coordinator.stop()
        view.delegate = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TranscriptTextView, context: Context) -> CGSize? {
        context.coordinator.size(proposedWidth: proposal.width, in: uiView)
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
        private var content: Content?
        private var sizes: [CGFloat: CGSize] = [:]

        func size(proposedWidth: CGFloat?, in view: TranscriptTextView) -> CGSize {
            let limit = TranscriptTextView.layoutWidth(proposedWidth)
            if let cached = sizes[limit] { return cached }
            let size = view.transcriptSize(proposedWidth: limit)
            if sizes.count >= 8 { sizes.removeAll() }
            sizes[limit] = size
            return size
        }
        private weak var view: TranscriptTextView?
        private var faviconTask: Task<Void, Never>?
        private let fade = TextRevealFade()
        /// How the reply was arriving when the text last changed. The change
        /// that ends a reply brings its last words, which arrive as the
        /// rest did.
        private var lastReveal: StreamReveal?

        /// Setting the text clears the reader's selection, so it is set only
        /// when the content itself changes. Under a streaming reply, what the
        /// change adds after the text already drawn fades in.
        func render(_ next: Content, revealing reveal: StreamReveal?, in view: TranscriptTextView) {
            self.view = view
            guard next != content else { return }
            content = next
            faviconTask?.cancel()
            faviconTask = nil
            let arriving = reveal ?? lastReveal
            lastReveal = reveal
            let tracksReveal = arriving != nil || fade.isActive
            if let added = draw(loadFavicons: true, tracksReveal: tracksReveal), let arriving {
                fade.reveal(added, as: arriving, in: view)
            }
        }

        func stop() {
            faviconTask?.cancel()
            fade.stop()
            view = nil
        }

        /// Sets the text view's text and answers what that added after the
        /// text already drawn, when adding is all it did. Words still fading
        /// in carry on where the text before them is unchanged.
        private func draw(loadFavicons: Bool, tracksReveal: Bool) -> NSRange? {
            guard let content, let view else { return nil }
            var pending: [String: URL] = [:]
            let text = SelectableTextRendering.attributedString(
                content.text,
                lineSpacing: content.lineSpacing,
                alignment: content.alignment,
                traits: view.traitCollection
            ) { url in
                if loadFavicons, pending.count < 12, let host = FaviconSource.host(for: url) {
                    pending[host] = url
                }
            }
            let shown = tracksReveal ? view.attributedText.string : ""
            let unchanged = tracksReveal ? shown.commonPrefix(with: text.string, options: .literal).utf16.count : 0
            let selection = view.selectedRange
            sizes.removeAll(keepingCapacity: true)
            view.attributedText = text
            view.updateFindRange()
            if tracksReveal {
                fade.carryOn(through: unchanged)
            } else {
                fade.stop()
            }
            if !loadFavicons, NSMaxRange(selection) <= text.length {
                view.selectedRange = selection
            }
            if !pending.isEmpty {
                let urls = Array(pending.values)
                faviconTask = Task { [weak self] in
                    var hasNewImage = false
                    for url in urls {
                        guard !Task.isCancelled else { return }
                        let image = await FaviconCache.shared.image(for: url)
                        hasNewImage = hasNewImage || image != nil
                    }
                    guard let self, hasNewImage, !Task.isCancelled else { return }
                    _ = self.draw(loadFavicons: false, tracksReveal: self.fade.isActive)
                }
            }
            guard tracksReveal else { return nil }
            guard unchanged == shown.utf16.count, text.length > unchanged else { return nil }
            return NSRange(location: unchanged, length: text.length - unchanged)
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content else { return defaultAction }
            return UIAction { [openURL] _ in
                openURL(url)
            }
        }

        /// A message that lifts when it is held opens no menu of its own
        /// for a link in it.
        func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            guard let view = textView as? TranscriptTextView, view.inlineSelection else { return nil }
            return UITextItem.MenuConfiguration(menu: defaultMenu)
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
    /// SwiftUI probes with nil, zero and infinity. Only pass finite,
    /// practical container dimensions into TextKit.
    static func layoutWidth(_ proposedWidth: CGFloat?) -> CGFloat {
        let naturalLimit: CGFloat = 2_048
        let limit = min(proposedWidth ?? naturalLimit, naturalLimit)
        return limit.isFinite && limit >= 1 ? limit : 0
    }

    func transcriptSize(proposedWidth: CGFloat?) -> CGSize {
        let limit = Self.layoutWidth(proposedWidth)
        guard limit > 0 else { return .zero }

        // A short bubble hugs its text. Long prose takes the available width
        // and needs only the TextKit layout pass, with no preliminary sizing.
        let width: CGFloat
        if attributedText.length <= 512 {
            let bounds = attributedText.boundingRect(
                with: CGSize(width: limit, height: 32_768),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            width = min(limit, ceil(bounds.width) + 1)
        } else {
            width = limit
        }
        let height = sizeThatFits(CGSize(width: width, height: 1)).height
        return CGSize(width: width, height: ceil(height))
    }

    weak var findScroll: ThreadFindScroll?
    private(set) var findRange: NSRange?
    private(set) var findTarget: ThreadFindTarget?

    func updateFindRange() {
        findRange = nil
        findTarget = nil
        guard findScroll != nil else { return }
        attributedText.enumerateAttribute(
            SelectableTextRendering.findKey,
            in: NSRange(location: 0, length: attributedText.length)
        ) { value, range, _ in
            guard let target = value as? ThreadFindTarget else { return }
            findTarget = target
            findRange = findRange.map { NSUnionRange($0, range) } ?? range
        }
        findScroll?.register(self)
    }

    /// Whether a press and hold selects a word here. A message that lifts
    /// when it is held keeps the hold for itself.
    var inlineSelection = true

    /// The text view's own long presses are set as each touch arrives:
    /// UIKit turns them back on after something presented over the chat
    /// leaves, so setting them once does not last.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for gesture in gestureRecognizers ?? [] where gesture is UILongPressGestureRecognizer {
            gesture.isEnabled = inlineSelection
        }
        return super.hitTest(point, with: event)
    }

    override func copy(_ sender: Any?) {
        guard selectedRange.location != NSNotFound,
              NSMaxRange(selectedRange) <= attributedText.length else { return }
        let selection = attributedText.attributedSubstring(from: selectedRange)
        UIPasteboard.general.string = SelectableTextRendering.plainText(selection)
    }
}

/// Draws the transcript's styled text for UIKit: the fonts and colours its
/// styles carry, and an icon before each web link or file reference.
enum SelectableTextRendering {
    static let findKey = NSAttributedString.Key(ThreadFindAttribute.name)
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
        if let target = run[ThreadFindAttribute.self] {
            attributes[findKey] = target
        }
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

    /// The site's favicon, a globe while it loads, or a badge for a PDF,
    /// followed by the gap before the label.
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
