import SwiftUI
import UIKit

private let markdownCodeBlockMaxHeight: CGFloat = 360

struct MarkdownText: View {
    var text: String
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var documentCards = false
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(MarkdownBlockParser.cachedParse(text)) { block in
                MarkdownBlockView(
                    kind: block.kind,
                    fontSize: fontSize,
                    findHighlight: findHighlight,
                    documentCards: documentCards,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                .equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Whether `text` holds a block with no width of its own: a table, code,
    /// a picture or a document card takes the width offered, where words
    /// take the width they need.
    static func fillsWidth(_ text: String) -> Bool {
        MarkdownBlockParser.cachedParse(text).contains { block in
            switch block.kind {
            case let .prose(value): DocumentFileResolver.documentLink(in: value) != nil
            case .heading, .list, .quote, .footnotes: false
            case .code, .math, .rule, .table, .image: true
            }
        }
    }
}

/// One block of a message. A transcript redraws on every streamed chunk, and
/// the callbacks its rows carry are new closures each time, so SwiftUI cannot
/// tell an unchanged block from a changed one. Blocks are compared by what
/// they draw instead: one that has not changed is not styled, measured or
/// laid out again. The callbacks must act the same for as long as it does.
private struct MarkdownBlockView: View, Equatable {
    @Environment(\.markdownFilePath) private var documentPath
    @Environment(\.transcriptSessionID) private var sessionID
    var kind: MarkdownBlock.Kind
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var documentCards: Bool
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    static func == (lhs: MarkdownBlockView, rhs: MarkdownBlockView) -> Bool {
        lhs.kind == rhs.kind &&
            lhs.fontSize == rhs.fontSize &&
            lhs.findHighlight == rhs.findHighlight &&
            lhs.documentCards == rhs.documentCards
    }

    var body: some View {
        switch kind {
        case let .prose(value):
            if documentCards, let sessionID, let link = DocumentFileResolver.documentLink(in: value) {
                MarkdownDocumentCard(sessionID: sessionID, link: link, onOpen: onOpenFileReference)
            } else {
                MarkdownProseText(
                    text: value,
                    fontSize: fontSize,
                    findHighlight: findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
            }
        case let .code(language, value):
            if documentPath != nil, let artifact = DocumentFileResolver.artifact(language: language, code: value) {
                ArtifactCard(artifact: artifact, onOpenURL: onOpenWebURL)
            } else {
                MarkdownCodeBlock(language: language, code: value, findHighlight: findHighlight)
            }
        case let .math(value):
            MarkdownMathBlock(expression: value, findHighlight: findHighlight)
        case let .heading(level, value):
            MarkdownHeading(
                level: level,
                text: value,
                baseFontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        case let .list(block):
            MarkdownList(
                items: block.items,
                orderedStart: block.orderedStart,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        case let .quote(value):
            MarkdownQuote(
                text: value,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        case .rule:
            MarkdownRule()
        case let .table(header, alignments, rows):
            MarkdownTable(
                header: header,
                alignments: alignments,
                rows: rows,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        case let .image(alt, source, title):
            MarkdownImageBlock(
                alt: alt,
                source: source,
                title: title,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        case let .footnotes(definitions):
            MarkdownFootnoteList(
                definitions: definitions,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
        }
    }
}

struct BoundedMarkdownText: View {
    var text: String
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var documentCards = false
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        MarkdownText(
            text: text,
            fontSize: fontSize,
            findHighlight: findHighlight,
            documentCards: documentCards,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownProseText: View, Equatable {
    @Environment(SkillCatalogStore.self) private var skillCatalog
    @Environment(\.markdownFilePath) private var documentPath
    @Environment(\.markdownOpenAnchor) private var openAnchor

    var text: String
    var fontSize: CGFloat
    var weight: Font.Weight = .regular
    var foreground: Color = JazTheme.ink
    var frameAlignment: Alignment = .leading
    var textAlignment: TextAlignment = .leading
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    /// Compared by what it draws, as a block is, so a list or table that
    /// grows leaves the items and cells it already has alone.
    static func == (lhs: MarkdownProseText, rhs: MarkdownProseText) -> Bool {
        lhs.text == rhs.text &&
            lhs.fontSize == rhs.fontSize &&
            lhs.weight == rhs.weight &&
            lhs.foreground == rhs.foreground &&
            lhs.frameAlignment == rhs.frameAlignment &&
            lhs.textAlignment == rhs.textAlignment &&
            lhs.findHighlight == rhs.findHighlight
    }

    /// Prose is selected in place; only inline math needs the flow layout,
    /// which draws each equation as its own view.
    var body: some View {
        if let mathContent {
            MarkdownInlineFlowText(
                content: mathContent,
                frameAlignment: frameAlignment,
                textAlignment: textAlignment,
                openURL: openURL
            )
        } else {
            SelectableText(text: attributed, alignment: textAlignment)
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                .environment(\.openURL, OpenURLAction { url in
                    openURL(url) ? .handled : .systemAction
                })
        }
    }

    private var attributed: AttributedString {
        var value = MarkdownProseAttributedCache.value(
            text: text,
            styleSignature: styleSignature,
            skillSignature: skillSignature
        ) {
            baseAttributed
        }
        TextFindHighlighter.apply(to: &value, highlight: findHighlight)
        return value
    }

    private var baseAttributed: AttributedString {
        let segments = MentionCodec.decode(linkedSource)
        var value = AttributedString()

        for segment in segments {
            if let mention = segment.mention {
                value += MentionTextStyle.attributedToken(segment.text, mention: mention, fontSize: fontSize)
            } else {
                value += proseAttributedString(segment.text)
            }
        }

        return value
    }

    private var mathContent: MarkdownInlineContent? {
        guard linkedSource.contains("\\(") && linkedSource.contains("\\)") else {
            return nil
        }
        let content = MarkdownInlineContent.parse(
            linkedSource,
            fontSize: fontSize,
            weight: weight,
            foreground: foreground,
            findHighlight: findHighlight,
            baseURL: documentPath.map { URL(fileURLWithPath: $0) }
        )
        return content.containsMath ? content : nil
    }

    private var styleSignature: String {
        "\(fontSize)|\(String(describing: weight))|\(String(describing: foreground))|\(documentPath ?? "")"
    }

    private var skillSignature: String {
        guard text.contains("$") else { return "" }
        return skillCatalog.markdownSkillSignature
    }

    private func proseAttributedString(_ source: String) -> AttributedString {
        MarkdownInlineStyle.attributedString(source, fontSize: fontSize, weight: weight, foreground: foreground, baseURL: documentPath.map { URL(fileURLWithPath: $0) })
    }

    private var linkedSource: String {
        FileReferenceParser.markdownLinkifyFileReferences(
            in: linkifyKnownSkills(text, sortedSkills: skillCatalog.markdownLinkSkills)
        )
    }

    private func openURL(_ url: URL) -> Bool {
        if url.scheme == nil, url.path.isEmpty, let fragment = url.fragment, let openAnchor {
            openAnchor(fragment.removingPercentEncoding ?? fragment)
            return true
        }
        if let reference = DocumentFileResolver.reference(from: url, relativeTo: documentPath) {
            onOpenFileReference(reference)
            return true
        }
        if JazDeepLink.parse(url) != nil {
            onOpenWebURL(url)
            return true
        }
        if Self.isPreviewableWebURL(url) {
            onOpenWebURL(url)
            return true
        }
        return false
    }

    private func linkifyKnownSkills(_ source: String, sortedSkills: [SkillInfo]) -> String {
        guard source.contains("$"), !sortedSkills.isEmpty else { return source }
        let characters = Array(source)
        var output = ""
        var index = 0
        var inInlineCode = false

        while index < characters.count {
            let character = characters[index]
            if character == "`" {
                inInlineCode.toggle()
                output.append(character)
                index += 1
                continue
            }

            if character == "$", !inInlineCode, canStartSkillToken(characters, at: index) {
                if let skill = sortedSkills.first(where: { matchesSkill($0, characters: characters, at: index) }) {
                    output += MentionCodec.encode(sigil: "$", name: skill.name, target: skill.path)
                    index += skill.name.count + 1
                    continue
                }
            }

            output.append(character)
            index += 1
        }

        return output
    }

    private func canStartSkillToken(_ characters: [Character], at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = characters[index - 1]
        return !(previous.isLetter || previous.isNumber || previous == "_" || previous == "[" || previous == "\\" || previous == "-")
    }

    private func matchesSkill(_ skill: SkillInfo, characters: [Character], at index: Int) -> Bool {
        let token = Array("$\(skill.name)")
        guard index + token.count <= characters.count else { return false }
        guard Array(characters[index..<(index + token.count)]) == token else { return false }
        let after = index + token.count
        guard after < characters.count else { return true }
        let next = characters[after]
        return !(next.isLetter || next.isNumber || next == "_" || next == "-")
    }

    private static func isPreviewableWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

private struct MarkdownHeading: View {
    @Environment(\.markdownFilePath) private var documentPath

    var level: Int
    var text: String
    var baseFontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        if documentPath != nil {
            heading.id(DocumentFileResolver.anchor(for: text))
        } else {
            heading
        }
    }

    private var heading: some View {
        MarkdownProseText(
            text: text,
            fontSize: size,
            weight: .semibold,
            foreground: JazTheme.ink,
            findHighlight: findHighlight,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .padding(.top, level <= 2 ? 4 : 1)
    }

    private var size: CGFloat {
        switch level {
        case 1: baseFontSize + 6
        case 2: baseFontSize + 4
        case 3: baseFontSize + 2
        default: baseFontSize + 1
        }
    }
}

private struct MarkdownList: View {
    var items: [MarkdownListItem]
    var orderedStart: Int?
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { offset in
                let item = items[offset]
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        markerView(for: item, offset: offset)
                        MarkdownProseText(
                            text: item.text,
                            fontSize: fontSize,
                            findHighlight: findHighlight,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                        .equatable()
                    }

                    ForEach(item.children.indices, id: \.self) { childIndex in
                        let child = item.children[childIndex]
                        MarkdownList(
                            items: child.items,
                            orderedStart: child.orderedStart,
                            fontSize: fontSize,
                            findHighlight: findHighlight,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                        .padding(.leading, markerWidth + 8)
                    }
                }
            }
        }
    }

    private var markerWidth: CGFloat {
        orderedStart == nil ? 14 : 30
    }

    @ViewBuilder
    private func markerView(for item: MarkdownListItem, offset: Int) -> some View {
        if let checked = item.taskState, orderedStart == nil {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.jazSystem(fontSize - 1, weight: .semibold))
                .foregroundStyle(checked ? JazTheme.ok : JazTheme.ink3)
                .frame(width: markerWidth, alignment: .trailing)
                .padding(.top, 2)
                .accessibilityLabel(checked ? "Completed task" : "Pending task")
        } else {
            Text(marker(for: offset))
                .font(orderedStart == nil ? JazFont.ui(fontSize, weight: .semibold) : JazFont.mono(fontSize - 1))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: markerWidth, alignment: .trailing)
                .padding(.top, 1)
                .textSelection(.disabled)
        }
    }

    private func marker(for offset: Int) -> String {
        orderedStart.map { "\($0 + offset)." } ?? "•"
    }
}

private struct MarkdownQuote: View {
    var text: String
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        MarkdownProseText(
            text: text,
            fontSize: fontSize,
            foreground: JazTheme.ink2,
            findHighlight: findHighlight,
            onOpenFileReference: onOpenFileReference,
            onOpenWebURL: onOpenWebURL
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
    }
}

private struct MarkdownRule: View {
    var body: some View {
        Rectangle()
            .fill(JazTheme.border)
            .frame(height: 0.5)
            .padding(.vertical, 4)
    }
}

private struct MarkdownFootnoteList: View {
    var definitions: [MarkdownFootnoteDefinition]
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(definitions) { definition in
                HStack(alignment: .top, spacing: 8) {
                    Text("[\(definition.number)]")
                        .font(JazFont.mono(max(10, fontSize - 2), weight: .semibold))
                        .foregroundStyle(JazTheme.primaryStrong)
                        .frame(width: 34, alignment: .trailing)
                        .padding(.top, 1)
                        .textSelection(.enabled)
                    MarkdownProseText(
                        text: definition.text.isEmpty ? definition.label : definition.text,
                        fontSize: max(11, fontSize - 1),
                        foreground: JazTheme.ink2,
                        findHighlight: findHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }
}

private struct MarkdownTable: View {
    var header: [String]
    var alignments: [MarkdownTableAlignment]
    var rows: [[String]]
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    @State private var cardWidth: CGFloat = 0

    private var columnCount: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }

    private var cardPadding: EdgeInsets {
        EdgeInsets(top: fontSize * 0.25, leading: fontSize, bottom: fontSize * 0.25, trailing: fontSize)
    }

    var body: some View {
        let widths = MarkdownTableColumns.widths(
            header: normalized(header),
            rows: rows.map(normalized),
            fontSize: fontSize,
            available: cardWidth - cardPadding.leading - cardPadding.trailing
        )
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                row(normalized(header), widths: widths, header: true)
                Rectangle()
                    .fill(JazTheme.border)
                    .frame(height: 1.5)
                ForEach(rows.indices, id: \.self) { index in
                    if index > 0 {
                        Rectangle()
                            .fill(JazTheme.border)
                            .frame(height: 0.5)
                    }
                    row(normalized(rows[index]), widths: widths, header: false)
                }
            }
            .padding(cardPadding)
        }
        .scrollDisabled(widths.reduce(0, +) <= cardWidth - cardPadding.leading - cardPadding.trailing + 0.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.border.opacity(0.6), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            cardWidth = width
        }
    }

    private func row(_ cells: [String], widths: [CGFloat], header: Bool) -> some View {
        GridRow {
            ForEach(cells.indices, id: \.self) { column in
                let alignment = column < alignments.count ? alignments[column] : .leading
                MarkdownProseText(
                    text: cells[column].isEmpty ? " " : cells[column],
                    fontSize: fontSize,
                    weight: header ? .semibold : .regular,
                    frameAlignment: alignment.frameAlignment,
                    textAlignment: alignment.textAlignment,
                    findHighlight: findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                .equatable()
                .padding(.vertical, fontSize * 0.6)
                .padding(.leading, column == 0 ? 0 : fontSize * 0.75)
                .padding(.trailing, column == cells.count - 1 ? 0 : fontSize * 0.75)
                .frame(width: column < widths.count ? widths[column] : nil, alignment: alignment.frameAlignment)
            }
        }
    }

    private func normalized(_ cells: [String]) -> [String] {
        if cells.count >= columnCount { return Array(cells.prefix(columnCount)) }
        return cells + Array(repeating: "", count: columnCount - cells.count)
    }
}

/// Column widths after the browser's automatic table layout, tuned for a
/// phone: each column wants its widest cell on one line and needs at least
/// its longest word. Spare room goes to the last column. When the table is
/// too wide, short columns (dates, amounts) keep one line and the long ones
/// wrap in proportion to how much they can; a table that must scroll gives
/// every column a readable width instead of squeezing it to single words.
enum MarkdownTableColumns {
    static func widths(header: [String], rows: [[String]], fontSize: CGFloat, available: CGFloat) -> [CGFloat] {
        let columns = header.indices
        var preferred = Array(repeating: CGFloat(0), count: header.count)
        var minimum = Array(repeating: CGFloat(0), count: header.count)
        for (index, cells) in ([header] + rows).enumerated() {
            let font = UIFont.systemFont(ofSize: fontSize * JazFont.scale, weight: index == 0 ? .semibold : .regular)
            for column in columns where column < cells.count {
                let text = plainText(cells[column])
                let padding = fontSize * 0.75 * (column == 0 || column == header.count - 1 ? 1 : 2)
                preferred[column] = max(preferred[column], measure(text, font: font) + padding)
                let longestWord = text.split(whereSeparator: \.isWhitespace).map { measure(String($0), font: font) }.max() ?? 0
                minimum[column] = max(minimum[column], longestWord + padding)
            }
        }
        guard available > 0 else { return preferred.map { $0.rounded(.up) } }
        let preferredTotal = preferred.reduce(0, +)
        if preferredTotal <= available {
            var widths = preferred
            if let last = widths.indices.last {
                widths[last] += available - preferredTotal
            }
            return widths.map { $0.rounded(.down) }
        }
        let short = available * 0.25
        let flexible = columns.filter { preferred[$0] > short }
        let room = available - columns.filter { preferred[$0] <= short }.map { preferred[$0] }.reduce(0, +)
        let flexibleMinimum = flexible.map { minimum[$0] }.reduce(0, +)
        let flexiblePreferred = flexible.map { preferred[$0] }.reduce(0, +)
        if !flexible.isEmpty, flexibleMinimum <= room, flexiblePreferred > flexibleMinimum {
            let share = (room - flexibleMinimum) / (flexiblePreferred - flexibleMinimum)
            var widths = preferred
            for column in flexible {
                widths[column] = minimum[column] + (preferred[column] - minimum[column]) * share
            }
            return widths.map { $0.rounded(.down) }
        }
        let readable = max(available * 0.6, fontSize * 8)
        return columns.map { max(minimum[$0], min(preferred[$0], readable)).rounded(.up) }
    }

    private static func measure(_ text: String, font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1
    }

    private static let link = try? NSRegularExpression(pattern: #"\[([^\]]*)\]\([^)]*\)"#)

    /// The visible text of a cell's inline Markdown, near enough to size it.
    /// A link keeps its label, with an em space standing in for its favicon.
    private static func plainText(_ markdown: String) -> String {
        var text = markdown
        if let link {
            text = link.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\u{2003}$1")
        }
        for marker in ["**", "__", "`", "~~"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        return text
    }
}

private struct MarkdownCodeBlock: View {
    var language: String?
    var code: String
    var findHighlight: TextFindHighlight?

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(renderedLanguageLabel)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    withAnimation(.easeOut(duration: 0.16)) {
                        copied = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        withAnimation(.easeOut(duration: 0.16)) {
                            copied = false
                        }
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(JazFont.ui(11, weight: .medium))
                        .foregroundStyle(copied ? JazTheme.ok : JazTheme.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Code copied" : "Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(JazTheme.surface)

            Divider().overlay(JazTheme.border)

            ScrollView([.horizontal, .vertical]) {
                Text(renderedCode)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: markdownCodeBlockMaxHeight)
            .background(JazTheme.bg)
        }
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }

    private var languageLabel: String {
        let value = language?.trimmed ?? ""
        return value.isEmpty ? "code" : value
    }

    private var renderedLanguageLabel: AttributedString {
        var attributed = AttributedString(languageLabel)
        attributed.font = JazFont.mono(10, weight: .medium)
        attributed.foregroundColor = JazTheme.ink3
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }

    private var renderedCode: AttributedString {
        var attributed = CodeSyntaxHighlighter.attributedText(
            code.isEmpty ? " " : code,
            language: language,
            fontSize: 12
        )
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

struct SkeletonRows: View {
    var count: Int = 6

    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .fill(JazTheme.surface2.opacity(index.isMultiple(of: 2) ? 0.75 : 0.55))
                    .frame(height: index == 0 ? 44 : 34)
                    .redacted(reason: .placeholder)
            }
        }
        .liveShimmer(color: JazTheme.surface2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

struct RuntimeBadge: View {
    var session: JazSession

    var body: some View {
        if session.isACP {
            Text(session.runtimeRef?.agent ?? "agent")
                .font(JazFont.mono(10, weight: .medium))
                .foregroundStyle(JazTheme.primaryStrong)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(JazTheme.primarySoft))
        }
    }
}

struct ACPStateModeBadge: View {
    var state: String?
    var modes: ACPModeState?

    private var normalizedState: String {
        SessionEventLogic.normalized(state)
    }

    private var currentModeID: String {
        modes?.currentModeID?.trimmed ?? ""
    }

    private var visible: Bool {
        !normalizedState.isEmpty || !currentModeID.isEmpty
    }

    private var stateLabel: String? {
        guard !normalizedState.isEmpty else { return nil }
        switch normalizedState {
        case "starting": return "starting"
        case "running": return "running"
        case "idle": return "idle"
        case "cancelled": return "cancelled"
        case "failed", "error": return "failed"
        default: return normalizedState.replacingOccurrences(of: "_", with: " ")
        }
    }

    private var modeLabel: String? {
        guard !currentModeID.isEmpty else { return nil }
        if let mode = modes?.availableModes?.first(where: { $0.id == currentModeID }),
           let name = mode.name?.trimmed,
           !name.isEmpty {
            return name
        }
        if currentModeID == modes?.planModeID?.trimmed {
            return "plan"
        }
        if currentModeID == modes?.executionModeID?.trimmed {
            return "execute"
        }
        return currentModeID.replacingOccurrences(of: "_", with: " ")
    }

    private var label: String {
        [stateLabel, modeLabel].compactMap { value in
            let trimmed = value?.trimmed ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }.joined(separator: " · ")
    }

    private var dotColor: Color {
        switch normalizedState {
        case "starting", "running":
            return JazTheme.running
        case "idle":
            return JazTheme.ok
        case "failed", "error":
            return JazTheme.danger
        case "cancelled":
            return JazTheme.ink3
        default:
            return currentModeID.isEmpty ? JazTheme.ink3 : JazTheme.primary
        }
    }

    var body: some View {
        if visible {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(label)
                    .lineLimit(1)
            }
            .font(JazFont.mono(10, weight: .medium))
            .foregroundStyle(JazTheme.ink2)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(JazTheme.bg))
            .overlay(
                Capsule()
                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
            )
            .accessibilityLabel("Agent state \(label)")
        }
    }
}

struct StatusDot: View {
    var status: String
    var error: String?
    var updatedAt: String?
    var lastActivityAt: String?

    var body: some View {
        switch status.trimmed.lowercased() {
        case "running":
            if runningVisible {
                Circle()
                    .fill(JazTheme.running)
                    .frame(width: 7, height: 7)
                    .symbolEffect(.pulse)
                    .accessibilityLabel("Running")
            }
        case "error", "failed":
            Circle()
                .fill(JazTheme.danger)
                .frame(width: 7, height: 7)
                .accessibilityLabel(error ?? "Error")
        case "interrupted":
            Image(systemName: "pause.circle.fill")
                .font(.jazSystem(11, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
                .accessibilityLabel("Interrupted. Send a message to resume.")
        default:
            EmptyView()
        }
    }

    private var runningVisible: Bool {
        guard updatedAt != nil || lastActivityAt != nil else { return true }
        let signal = SessionLiveness.signal(
            running: true,
            updatedAt: updatedAt ?? "",
            lastActivityAt: lastActivityAt
        )
        return signal.countsAsCurrentWork
    }
}
