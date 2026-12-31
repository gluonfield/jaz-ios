import SwiftUI
import UIKit

struct MarkdownText: View {
    var text: String
    var fontSize: CGFloat = 16
    var findHighlight: TextFindHighlight?
    var documentCards = false
    var repairingTail = false
    @Environment(\.readsFullMarkdown) private var readsFullMarkdown
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    var body: some View {
        Group {
            if text.utf8.count > TranscriptTextBudget.documentBytes, !readsFullMarkdown {
                LongMessagePreview(
                    excerpt: MessageReply.excerpt(text),
                    fontSize: fontSize,
                    findExcerpt: findHighlight.flatMap { highlight in
                        FindExcerpt.make(in: MarkdownFindSource.passages(in: text), highlight: highlight)
                    }
                ) {
                    MarkdownReaderSheet(source: text) {
                        MarkdownText(
                            text: text,
                            fontSize: fontSize,
                            documentCards: documentCards,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                    }
                }
            } else {
                document
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var document: some View {
        if text.utf8.count > TranscriptTextBudget.documentBytes {
            PreparedMarkdownContent(input: text, prepare: { MarkdownBlockParser.parse($0) }) { prepared in
                LazyVStack(alignment: .leading, spacing: 9) {
                    blocks(prepared ?? [])
                }
            }
        } else {
            let source = repairingTail && findHighlight == nil ? MarkdownStreamingTail.shown(text) : text
            VStack(alignment: .leading, spacing: 9) {
                blocks(MarkdownBlockParser.cachedParse(source))
            }
        }
    }

    private func blocks(_ blocks: [MarkdownBlock]) -> some View {
        var cursor = FindPassageCursor(highlight: findHighlight)
        let highlights = blocks.map { block in
            findHighlight.flatMap { _ in cursor.take(MarkdownFindSource.passages(of: block.kind)) }
        }
        return ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
            MarkdownBlockView(
                kind: block.kind,
                fontSize: fontSize,
                findHighlight: highlights[index],
                documentCards: documentCards,
                onOpenFileReference: onOpenFileReference,
                onOpenWebURL: onOpenWebURL
            )
            .equatable()
        }
    }

    /// Whether `text` holds a block with no width of its own: a table, code,
    /// a picture or a document card takes the width offered, where words
    /// take the width they need.
    static func fillsWidth(_ text: String) -> Bool {
        if text.utf8.count > TranscriptTextBudget.inlineBytes { return true }
        return MarkdownBlockParser.cachedParse(text).contains { block in
            switch block.kind {
            case let .prose(value):
                value == "jaz://machine/folders" || DocumentFileResolver.documentLink(in: value) != nil || !PluginSuggestions.ids(in: value).isEmpty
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
    @Environment(\.leaveMarkdownReader) private var leaveMarkdownReader
    @Environment(\.markdownArtifactMode) private var artifactMode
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
            let ids = documentCards && findHighlight == nil ? PluginSuggestions.ids(in: value) : []
            if documentCards, findHighlight == nil, value == "jaz://machine/folders" {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Folder access", systemImage: "folder.badge.plus").font(.headline)
                    Text("Open this chat in Jaz Desktop on the computer with the folder, then choose Review access.")
                        .font(.subheadline)
                        .foregroundStyle(JazTheme.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .jazPanelBackground()
            } else if !ids.isEmpty {
                PluginSuggestions(ids: ids)
            } else if findHighlight == nil, documentCards, value.utf8.count <= TranscriptTextBudget.inlineBytes, let sessionID, let link = DocumentFileResolver.documentLink(in: value) {
                MarkdownDocumentCard(sessionID: sessionID, link: link, onOpen: openFile)
            } else {
                MarkdownProseText(
                    text: value,
                    fontSize: fontSize,
                    findHighlight: findHighlight,
                    onOpenFileReference: openFile,
                    onOpenWebURL: openWeb
                )
            }
        case let .code(language, value):
            codeBlock(language: language, value: value)
        case let .math(value):
            if value.utf8.count <= TranscriptTextBudget.inlineBytes {
                withFindContext {
                    MarkdownMathBlock(expression: value, findHighlight: nil)
                }
            } else {
                // The source is indexed as a single math passage without a
                // language header. Keep that same passage available in Find.
                withFindContext {
                    MarkdownCodeBlock(language: "LaTeX", code: value, findHighlight: nil)
                }
            }
        case let .heading(level, value):
            MarkdownHeading(
                level: level,
                text: value,
                baseFontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: openFile,
                onOpenWebURL: openWeb
            )
        case let .list(block):
            MarkdownList(
                block: block,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: openFile,
                onOpenWebURL: openWeb
            )
        case let .quote(value):
            MarkdownQuote(
                text: value,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: openFile,
                onOpenWebURL: openWeb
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
                onOpenFileReference: openFile,
                onOpenWebURL: openWeb
            )
        case let .image(alt, source, title):
            withFindContext {
                MarkdownImageBlock(
                    alt: alt,
                    source: source,
                    title: title,
                    fontSize: fontSize,
                    findHighlight: nil,
                    onOpenFileReference: openFile,
                    onOpenWebURL: openWeb
                )
            }
        case let .footnotes(definitions):
            MarkdownFootnoteList(
                definitions: definitions,
                fontSize: fontSize,
                findHighlight: findHighlight,
                onOpenFileReference: openFile,
                onOpenWebURL: openWeb
            )
        }
    }

    @ViewBuilder
    private func codeBlock(language: String?, value: String) -> some View {
        switch (DocumentFileResolver.embed(language: language, code: value), artifactMode) {
        case let (.map(map), .preview):
            withFindContext { MarkdownEmbedPreviewRow(title: map.title, kind: "Map") }
        case let (.map(map), _):
            withFindContext { PlaceMapView(map: map, findHighlight: nil) }
        case let (.artifact(artifact), .preview):
            withFindContext { MarkdownEmbedPreviewRow(title: artifact.title, kind: "Interactive widget") }
        case let (.artifact(artifact), .live):
            withFindContext {
                ArtifactCard(artifact: artifact, onOpenFileReference: openFile, onOpenURL: openWeb)
            }
        default:
            MarkdownCodeBlock(language: language, code: value, findHighlight: findHighlight)
        }
    }

    @ViewBuilder
    private func withFindContext<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if let findHighlight, let excerpt = FindExcerpt.make(in: MarkdownFindSource.passages(of: kind), highlight: findHighlight) {
            VStack(alignment: .leading, spacing: 6) {
                content()
                FindExcerptText(excerpt: excerpt, fontSize: fontSize)
            }
        } else {
            content()
        }
    }

    private func openFile(_ reference: FileReference) {
        openInTranscript { onOpenFileReference(reference) }
    }

    private func openWeb(_ url: URL) {
        openInTranscript { onOpenWebURL(url) }
    }

    private func openInTranscript(_ action: @escaping () -> Void) {
        if let leaveMarkdownReader {
            leaveMarkdownReader.perform(action)
        } else {
            action()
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

    var body: some View {
        Group {
            if let findHighlight, text.utf8.count > TranscriptTextBudget.inlineBytes,
               let excerpt = FindExcerpt.make(in: MarkdownFindSource.inline(text), highlight: findHighlight) {
                FindExcerptText(excerpt: excerpt, fontSize: fontSize)
            } else if text.utf8.count > TranscriptTextBudget.inlineBytes {
                let request = MarkdownInlineRequest(
                    source: text,
                    baseURL: documentPath.map { URL(fileURLWithPath: $0) },
                    skills: text.contains("$") ? skillCatalog.markdownLinkSkills : []
                )
                PreparedMarkdownContent(input: request, prepare: { $0.prepare() }) { rows in
                    formattedRows(rows ?? [])
                }
            } else if findHighlight == nil, let mathContent {
                MarkdownInlineFlowText(
                    content: mathContent,
                    frameAlignment: frameAlignment,
                    textAlignment: textAlignment,
                    openURL: openURL
                )
            } else {
                SelectableText(text: attributed, alignment: textAlignment)
            }
        }
        .frame(maxWidth: .infinity, alignment: frameAlignment)
        .environment(\.openURL, OpenURLAction { url in
            openURL(url) ? .handled : .systemAction
        })
    }

    /// A text the transcript draws whole lays out all its rows, so it is as
    /// tall wherever it is drawn as its rows are. Only a document's rows wait
    /// to scroll into view, their heights guessed until then.
    @ViewBuilder
    private func formattedRows(_ rows: [MarkdownInlineRequest.Row]) -> some View {
        let offsets = MarkdownOccurrenceOffsets(rows: rows, highlight: findHighlight)
        let each = ForEach(rows.indices, id: \.self) { index in
            let highlight = offsets.highlight(at: index)
            switch rows[index] {
            case let .text(fragments):
                SelectableText(text: styled(fragments, highlight: highlight), alignment: textAlignment)
            case let .math(expression):
                NativeLatexText(latex: expression, fontSize: fontSize, mode: .inline, textColor: foreground)
                    .accessibilityLabel(expression)
            }
        }
        if text.utf8.count <= TranscriptTextBudget.documentBytes {
            VStack(alignment: .leading, spacing: 4) { each }
        } else {
            LazyVStack(alignment: .leading, spacing: 4) { each }
        }
    }

    private func styled(_ fragments: [MarkdownInlineRequest.Fragment], highlight: TextFindHighlight?) -> AttributedString {
        var text = AttributedString()
        for fragment in fragments {
            switch fragment {
            case let .syntax(syntax):
                text += MarkdownInlineStyle.styled(syntax, fontSize: fontSize, weight: weight, foreground: foreground)
            case let .mention(value, mention):
                text += MentionTextStyle.attributedToken(value, mention: mention, fontSize: fontSize)
            }
        }
        TextFindHighlighter.apply(to: &text, highlight: highlight)
        return text
    }

    private var attributed: AttributedString {
        var value = MarkdownProseAttributedCache.value(
            text: text,
            styleSignature: styleSignature,
            skillSignature: skillSignature
        ) {
            baseAttributed(linkedSource)
        }
        TextFindHighlighter.apply(to: &value, highlight: findHighlight)
        return value
    }

    private func baseAttributed(_ linked: String) -> AttributedString {
        let segments = MentionCodec.decode(linked)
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
        guard text.contains("\\(") && text.contains("\\)") else {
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
            in: MarkdownInlineSource.linkifyKnownSkills(text, sortedSkills: skillCatalog.markdownLinkSkills)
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

    private static func isPreviewableWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

private struct MarkdownOccurrenceOffsets {
    let highlight: TextFindHighlight?
    let offsets: [Int]

    init(rows: [MarkdownInlineRequest.Row], highlight: TextFindHighlight?) {
        self.highlight = highlight
        guard let highlight else {
            offsets = []
            return
        }
        var count = 0
        offsets = rows.map { row in
            let offset = count
            let text = switch row {
            case let .text(fragments): fragments.map(\.text).joined()
            case let .math(expression): expression
            }
            count += TextFindHighlighter.occurrenceCount(in: text, highlight: highlight)
            return offset
        }
    }

    func highlight(at index: Int) -> TextFindHighlight? {
        highlight?.offset(by: offsets[index])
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
    var block: MarkdownListBlock
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        if block.items.count <= 32 || findHighlight != nil {
            listRows(block.items.indices)
        } else {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(stride(from: 0, to: block.items.count, by: 32)), id: \.self) { start in
                    listRows(start..<min(start + 32, block.items.count))
                }
            }
        }
    }

    private func listRows(_ indices: Range<Int>) -> some View {
        var cursor = FindPassageCursor(highlight: findHighlight)
        let highlights = block.items.map { item in
            let text = findHighlight.flatMap { _ in cursor.take(MarkdownFindSource.inline(item.text)) }
            let children = item.children.map { child in
                findHighlight.flatMap { _ in cursor.take(MarkdownFindSource.listPassages(child)) }
            }
            return (text, children)
        }
        return Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(indices, id: \.self) { offset in
                let item = block.items[offset]
                GridRow {
                    markerView(for: item, offset: offset)
                        .fixedSize()
                        .gridColumnAlignment(.trailing)

                    MarkdownProseText(
                        text: item.text,
                        fontSize: fontSize,
                        findHighlight: highlights[offset].0,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                    .equatable()
                }

                ForEach(item.children.indices, id: \.self) { childIndex in
                    // Span the row so parent marker widths don't accumulate at large text sizes.
                    MarkdownList(
                        block: item.children[childIndex],
                        fontSize: fontSize,
                        findHighlight: highlights[offset].1[childIndex],
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                    .padding(.leading, JazSpacing.lg)
                }
            }
        }
    }

    @ViewBuilder
    private func markerView(for item: MarkdownListItem, offset: Int) -> some View {
        if let checked = item.taskState {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.jazSystem(fontSize - 1, weight: .semibold))
                .foregroundStyle(checked ? JazTheme.ok : JazTheme.ink3)
                .padding(.top, 2)
                .accessibilityLabel(checked ? "Completed task" : "Pending task")
        } else {
            Text(marker(at: offset))
                .font(block.orderedStart == nil ? JazFont.ui(fontSize, weight: .semibold) : JazFont.mono(fontSize - 1))
                .foregroundStyle(JazTheme.ink3)
                .padding(.top, 1)
                .textSelection(.disabled)
        }
    }

    private func marker(at offset: Int) -> String {
        guard let start = block.orderedStart else { return "•" }
        let (number, overflow) = start.addingReportingOverflow(offset)
        return "\(overflow ? Int.max : number)."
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
        var cursor = FindPassageCursor(highlight: findHighlight)
        let highlights = definitions.map { definition in
            findHighlight.flatMap { _ in cursor.take(MarkdownFindSource.inline(MarkdownFindSource.footnoteText(definition))) }
        }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(definitions.enumerated()), id: \.element.id) { index, definition in
                HStack(alignment: .top, spacing: 8) {
                    Text("[\(definition.number)]")
                        .font(JazFont.mono(max(10, fontSize - 2), weight: .semibold))
                        .foregroundStyle(JazTheme.primaryStrong)
                        .frame(width: 34, alignment: .trailing)
                        .padding(.top, 1)
                        .textSelection(.enabled)
                    MarkdownProseText(
                        text: MarkdownFindSource.footnoteText(definition),
                        fontSize: max(11, fontSize - 1),
                        foreground: JazTheme.ink2,
                        findHighlight: highlights[index],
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

/// What a compact document preview shows for an embed it does not draw.
private struct MarkdownEmbedPreviewRow: View {
    var title: String
    var kind: String

    var body: some View {
        Text("\(title) · \(kind)")
            .font(JazFont.ui(12))
            .foregroundStyle(JazTheme.ink3)
            .lineLimit(2)
    }
}
