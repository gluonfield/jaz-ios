import SwiftUI

enum FlowLayoutHorizontalAlignment {
    case leading
    case center
    case trailing
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat?
    var horizontalAlignment: FlowLayoutHorizontalAlignment = .leading

    private var verticalSpacing: CGFloat {
        lineSpacing ?? spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let availableWidth = wrappingWidth(proposal.width)
        let rows = arrangedRows(for: subviews, wrappingAt: availableWidth)
        let width = availableWidth ?? rows.map(\.width).max() ?? 0
        let height = rows.enumerated().reduce(CGFloat.zero) { total, entry in
            total + entry.element.height + (entry.offset == rows.count - 1 ? 0 : verticalSpacing)
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let availableWidth = wrappingWidth(bounds.width)
        let rows = arrangedRows(for: subviews, wrappingAt: availableWidth)
        var y = bounds.minY

        for row in rows {
            var x = rowStartX(for: row.width, in: bounds)
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct Item {
        var index: Int
        var size: CGSize
    }

    private struct Row {
        var items: [Item]
        var width: CGFloat
        var height: CGFloat
    }

    private func wrappingWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite, width > 0 else { return nil }
        return width
    }

    private func arrangedRows(for subviews: Subviews, wrappingAt availableWidth: CGFloat?) -> [Row] {
        var rows: [Row] = []
        var items: [Item] = []
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0

        func flushRow() {
            guard !items.isEmpty else { return }
            rows.append(Row(items: items, width: rowWidth, height: rowHeight))
            items.removeAll()
            rowWidth = 0
            rowHeight = 0
        }

        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            if let availableWidth, size.width > availableWidth {
                size = subviews[index].sizeThatFits(ProposedViewSize(width: availableWidth, height: nil))
                // A wrapped item owns this row; following punctuation belongs
                // after its final line, rather than beside its first line.
                size.width = availableWidth
            }
            let proposedWidth = items.isEmpty ? size.width : rowWidth + spacing + size.width
            if let availableWidth, !items.isEmpty, proposedWidth > availableWidth {
                flushRow()
            }

            items.append(Item(index: index, size: size))
            rowWidth = items.count == 1 ? size.width : rowWidth + spacing + size.width
            rowHeight = max(rowHeight, size.height)
        }

        flushRow()
        return rows
    }

    private func rowStartX(for rowWidth: CGFloat, in bounds: CGRect) -> CGFloat {
        guard rowWidth <= bounds.width else { return bounds.minX }
        switch horizontalAlignment {
        case .leading:
            return bounds.minX
        case .center:
            return bounds.minX + (bounds.width - rowWidth) / 2
        case .trailing:
            return bounds.maxX - rowWidth
        }
    }
}
