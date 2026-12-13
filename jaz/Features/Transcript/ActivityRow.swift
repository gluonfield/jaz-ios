import SwiftUI

/// Type and rhythm shared by every line of a turn's activity log: thoughts,
/// tool runs, "Worked for" and the live status line. Desktop sets these one
/// step below prose (13 against 14 px); the phone keeps that relation at its
/// own reading size, and draws desktop's glyphs in the same proportion to
/// their label.
enum ActivityRowMetrics {
    static let labelSize: CGFloat = 14
    static let metaSize: CGFloat = 11.5
    static let rowHeight: CGFloat = 40
    static let symbolSpacing: CGFloat = 8
    /// Desktop's line: a 14 px glyph, 12 px spinner and 13 px chevron.
    static let symbolSize = desktopSize(14, beside: labelSize)
    static let spinnerSize = desktopSize(12, beside: labelSize)
    static let chevronSize = desktopSize(13, beside: labelSize)
    /// Where a line's opened details start: under its label, past the glyph.
    static let detailIndent = symbolSize + symbolSpacing

    /// A call on a run's rail: desktop's 12 px glyph in a 20 px circle, a
    /// 12 px chevron and spinner, and its details 28 px in.
    static let railLabelSize: CGFloat = 13
    static let railRowHeight: CGFloat = 36
    static let railCircleSize = desktopSize(20, beside: railLabelSize)
    static let railSymbolSize = desktopSize(12, beside: railLabelSize)
    static let railDetailIndent = desktopSize(28, beside: railLabelSize)

    /// A size desktop draws beside its 13 px activity label, in the same
    /// proportion to a phone label of `label` points.
    private static func desktopSize(_ size: CGFloat, beside label: CGFloat) -> CGFloat {
        size * label * JazFont.scale / 13
    }
}

/// One line of the activity log, as desktop's disclosure trigger draws it: a
/// glyph, the title, metadata such as a duration, a spinner while the work
/// runs and a chevron when there is something to open.
struct ActivityRowLabel: View {
    var icon: LucideIcon?
    var pluginIcon: String?
    var title: String
    var weight: Font.Weight = .regular
    var findHighlight: TextFindHighlight?
    var meta = ""
    var failed = false
    var running = false
    /// The title shimmers while its work is under way, as desktop's
    /// `live-shimmer` label.
    var shimmers = false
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
    @ScaledMetric(relativeTo: .subheadline) private var spinnerSize = ActivityRowMetrics.spinnerSize
    @ScaledMetric(relativeTo: .subheadline) private var chevronSize = ActivityRowMetrics.chevronSize
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = ActivityRowMetrics.rowHeight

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
            if let icon {
                ActivityIcon(fallback: icon, pluginIcon: pluginIcon, size: symbolSize)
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
                    LucideSpinner(size: spinnerSize)
                }
                if expandable {
                    LucideGlyph(icon: .chevronRight, size: chevronSize)
                        .rotationEffect(.degrees(open ? 90 : 0))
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
        .liveShimmer(active: shimmers)
    }
}

struct ActivityIcon: View {
    let fallback: LucideIcon
    var pluginIcon: String?
    let size: CGFloat

    @State private var rendered: (icon: String, image: UIImage)?

    var body: some View {
        Group {
            if let rendered, rendered.icon == pluginIcon {
                Image(uiImage: rendered.image.withRenderingMode(.alwaysOriginal))
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else if let pluginIcon {
                LucideGlyph(icon: fallback, size: size)
                    .task(id: pluginIcon) {
                        if let image = await MCPAppIconRenderer.shared.image(for: pluginIcon, side: 24),
                           !Task.isCancelled { rendered = (pluginIcon, image) }
                    }
            } else {
                LucideGlyph(icon: fallback, size: size)
            }
        }
        .accessibilityHidden(true)
    }
}
