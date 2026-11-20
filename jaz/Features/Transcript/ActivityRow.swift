import SwiftUI

/// Type and rhythm shared by every line of a turn's activity log: thoughts,
/// tool runs, "Worked for" and the live status line. Desktop sets these one
/// step below prose (13 against 14 px); the phone keeps that relation at its
/// own reading size.
enum ActivityRowMetrics {
    static let labelSize: CGFloat = 14
    static let metaSize: CGFloat = 11.5
    static let symbolSize: CGFloat = 13
    static let chevronSize: CGFloat = 10.5
    static let rowHeight: CGFloat = 40
    static let symbolWidth: CGFloat = 18
    static let symbolSpacing: CGFloat = 8
    /// Where a line's opened details start: under its label, past the glyph.
    static let detailIndent = symbolWidth + symbolSpacing
}

/// One line of the activity log, as desktop's disclosure trigger draws it: a
/// glyph, the title, metadata such as a duration, a spinner while the work
/// runs and a chevron when there is something to open.
struct ActivityRowLabel: View {
    var symbol: String?
    var title: String
    var weight: Font.Weight = .regular
    var findHighlight: TextFindHighlight?
    var meta = ""
    var failed = false
    var running = false
    var expandable = false
    var open = false
    /// Sweeps the line in as it first shows: a tool arriving mid-turn.
    var sweepsIn = false
    /// The title before a tool joined the line mid-turn: only what the title
    /// gained since sweeps in.
    var sweptFrom: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = ActivityRowMetrics.labelSize
    @ScaledMetric(relativeTo: .caption) private var metaSize = ActivityRowMetrics.metaSize
    @ScaledMetric(relativeTo: .subheadline) private var symbolSize = ActivityRowMetrics.symbolSize
    @ScaledMetric(relativeTo: .subheadline) private var chevronSize = ActivityRowMetrics.chevronSize
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = ActivityRowMetrics.rowHeight
    @ScaledMetric(relativeTo: .subheadline) private var symbolWidth = ActivityRowMetrics.symbolWidth

    var body: some View {
        HStack(spacing: ActivityRowMetrics.symbolSpacing) {
            // The sweep crosses the line's content, not the empty width after it.
            if sweepsIn {
                ToolSweepIn(finished: sweptFrom != nil) {
                    line
                }
            } else {
                line
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(JazTheme.ink3)
        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var line: some View {
        HStack(spacing: ActivityRowMetrics.symbolSpacing) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.jazSystem(symbolSize, weight: .regular))
                    .frame(width: symbolWidth)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                if let sweptFrom {
                    ToolSweepIn(shown: Text(sweptFrom).font(JazFont.ui(labelSize, weight: weight)).monospacedDigit()) {
                        titleText
                    }
                    .id(sweptFrom)
                } else {
                    titleText
                }
                if running {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(JazTheme.ink3)
                        .accessibilityLabel("Running")
                }
                if expandable {
                    Image(systemName: "chevron.right")
                        .font(.jazSystem(chevronSize, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
                if !meta.isEmpty {
                    Text(highlightedInlineText(
                        meta,
                        font: JazFont.ui(metaSize),
                        color: failed ? JazTheme.danger : JazTheme.ink3,
                        findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                            in: title, highlight: findHighlight
                        ))
                    ))
                    .monospacedDigit()
                    .fixedSize()
                }
            }
        }
    }

    private var titleText: some View {
        Text(highlightedInlineText(
            title,
            font: JazFont.ui(labelSize, weight: weight),
            color: JazTheme.ink3,
            findHighlight: findHighlight
        ))
        .monospacedDigit()
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        .truncationMode(.tail)
        .multilineTextAlignment(.leading)
    }
}
