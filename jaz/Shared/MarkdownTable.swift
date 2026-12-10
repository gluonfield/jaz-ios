import SwiftUI
import UIKit

struct MarkdownTable: View {
    var header: [String]
    var alignments: [MarkdownTableAlignment]
    var rows: [[String]]
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    @State private var readsTable = false
    @State private var cardWidth: CGFloat = 0
    @Environment(\.streamReveal) private var reveal

    private var columnCount: Int {
        max(header.count, rows.lazy.map(\.count).max() ?? 0)
    }

    private var cardPadding: EdgeInsets {
        EdgeInsets(top: fontSize * 0.25, leading: fontSize, bottom: fontSize * 0.25, trailing: fontSize)
    }

    var body: some View {
        let tall = rows.count > 32
        let search = searchHighlights
        let visibleRows = tall ? rows[previewRange(activeRow: search.activeRow)] : rows[...]
        VStack(alignment: .leading, spacing: 0) {
            let widths = columnWidths(available: cardWidth, additionalRows: visibleRows)
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    tableRows(visibleRows, widths: widths, highlights: search.rows)
                }
                .padding(cardPadding)
            }
            .scrollDisabled(widths.reduce(0, +) <= cardWidth - cardPadding.leading - cardPadding.trailing + 0.5)
            if tall {
                Button("Read full table", systemImage: "arrow.up.right.square") { readsTable = true }
                    .font(JazFont.ui(14, weight: .semibold))
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .padding(.horizontal, fontSize)
            }
        }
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
        .sheet(isPresented: $readsTable) {
            MarkdownReaderSheet(title: "Table", source: tableSource, axes: [.horizontal, .vertical]) {
                let widths = columnWidths(available: 0)
                LazyVStack(alignment: .leading, spacing: 0) {
                    tableRows(rows[...], widths: widths)
                }
            }
        }
    }

    private var tableSource: String {
        let divider = header.indices.map { column in
            switch column < alignments.count ? alignments[column] : .leading {
            case .leading: "---"
            case .center: ":---:"
            case .trailing: "---:"
            }
        }
        return ([header, divider] + rows).map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
    }

    private func columnWidths(available: CGFloat, additionalRows: ArraySlice<[String]> = []) -> [CGFloat] {
        let columns = columnCount
        let afterSample = additionalRows.indices.drop(while: { $0 < 32 })
        let sample = Array(rows.prefix(32)) + afterSample.map { additionalRows[$0] }
        return MarkdownTableColumns.widths(
            header: normalized(header, columns: columns),
            rows: sample.map { normalized($0, columns: columns) },
            fontSize: fontSize,
            available: available - cardPadding.leading - cardPadding.trailing
        )
    }

    private func previewRange(activeRow: Int?) -> Range<Int> {
        let start = min(max(0, (activeRow ?? 0) - 1), rows.count - 3)
        return start..<(start + 3)
    }

    private var searchHighlights: (rows: [[TextFindHighlight?]], activeRow: Int?) {
        guard let findHighlight else { return ([], nil) }
        var cursor = FindPassageCursor(highlight: findHighlight)
        var activeRow: Int?
        let highlights = ([header] + rows).enumerated().map { index, row in
            row.map { cell in
                let count = findHighlight.matcher.count(in: MarkdownFindSource.inline(cell))
                let highlight = cursor.take(count: count)
                if let highlight, highlight.includesActive(in: count), index > 0 {
                    activeRow = index - 1
                }
                return highlight
            }
        }
        // For a passive hit below the preview, reveal the first matching row.
        let first = highlights.firstIndex { $0.contains(where: { $0 != nil }) }
        return (highlights, activeRow ?? first.flatMap { $0 > 0 ? $0 - 1 : nil })
    }

    @ViewBuilder
    private func tableRows(
        _ visibleRows: ArraySlice<[String]>,
        widths: [CGFloat],
        highlights: [[TextFindHighlight?]] = []
    ) -> some View {
        row(normalized(header, columns: widths.count), widths: widths, header: true, highlights: highlights.first ?? [])
        Rectangle()
            .fill(JazTheme.border)
            .frame(height: 1.5)
        ForEach(visibleRows.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 0) {
                if index > 0 {
                    Rectangle()
                        .fill(JazTheme.border)
                        .frame(height: 0.5)
                }
                row(
                    normalized(visibleRows[index], columns: widths.count),
                    widths: widths,
                    header: false,
                    highlights: highlights.isEmpty ? [] : highlights[index + 1]
                )
            }
        }
    }

    private func row(_ cells: [String], widths: [CGFloat], header: Bool, highlights: [TextFindHighlight?]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(cells.indices, id: \.self) { column in
                let alignment = column < alignments.count ? alignments[column] : .leading
                MarkdownProseText(
                    text: cells[column].isEmpty ? " " : cells[column],
                    fontSize: fontSize,
                    weight: header ? .semibold : .regular,
                    frameAlignment: alignment.frameAlignment,
                    textAlignment: alignment.textAlignment,
                    findHighlight: column < highlights.count ? highlights[column] : nil,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
                .equatable()
                .environment(\.streamReveal, reveal.map { _ in .whole })
                .padding(.vertical, fontSize * 0.6)
                .padding(.leading, column == 0 ? 0 : fontSize * 0.75)
                .padding(.trailing, column == cells.count - 1 ? 0 : fontSize * 0.75)
                .frame(width: column < widths.count ? widths[column] : nil, alignment: alignment.frameAlignment)
            }
        }
    }

    private func normalized(_ cells: [String], columns: Int) -> [String] {
        if cells.count >= columns { return Array(cells.prefix(columns)) }
        return cells + Array(repeating: "", count: columns - cells.count)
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
                let text = plainText(String(cells[column].prefix(512)))
                let padding = fontSize * 0.75 * (column == 0 || column == header.count - 1 ? 1 : 2)
                preferred[column] = max(preferred[column], min(measure(text, font: font), fontSize * 40) + padding)
                let longestWord = text.split(whereSeparator: \.isWhitespace).map { measure(String($0.prefix(32)), font: font) }.max() ?? 0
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
