import SwiftUI

/// A run of tool calls, agent actions among them, drawn as one line. The line
/// decides whether it sweeps in as it is made, before it can read the
/// environment, so the calls that just arrived are read for it here.
struct ToolRunDisclosure: View {
    var calls: [ACPToolCall]
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void = { _ in }

    @Environment(\.arrivedToolIDs) private var arrivedToolIDs

    var body: some View {
        ForEach(ACPToolCall.groupedByPlugin(calls), id: \.first?.id) { group in
            ToolRunLine(
                calls: group,
                active: active,
                findHighlight: findHighlight,
                arrived: arrivedToolIDs,
                onOpenWebURL: onOpenWebURL
            )
        }
    }
}

// The search index and displayed groups walk the same text in the same order.
func toolFindHighlights(
    _ texts: [(id: String, text: String)],
    startingAt highlight: TextFindHighlight?
) -> [String: TextFindHighlight] {
    guard let highlight else {
        return [:]
    }
    var offset = 0
    var highlights: [String: TextFindHighlight] = [:]
    for item in texts {
        highlights[item.id] = highlight.offset(by: offset)
        offset += TextFindHighlighter.occurrenceCount(in: item.text, highlight: highlight)
    }
    return highlights
}

/// A lone call opens its details directly. A run opens onto its calls.
private struct ToolRunLine: View {
    var calls: [ACPToolCall]
    var active: Bool
    var findHighlight: TextFindHighlight?
    /// Calls that have just arrived during the turn.
    var arrived: Set<String>
    var onOpenWebURL: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var railCircleSize = ActivityRowMetrics.railCircleSize
    @State private var open = false
    @State private var openCallIDs: Set<String> = []
    @State private var sweepsIn: Bool
    @State private var sweptFrom: String?

    init(
        calls: [ACPToolCall],
        active: Bool,
        findHighlight: TextFindHighlight?,
        arrived: Set<String>,
        onOpenWebURL: @escaping (URL) -> Void
    ) {
        self.calls = calls
        self.active = active
        self.findHighlight = findHighlight
        self.arrived = arrived
        self.onOpenWebURL = onOpenWebURL
        // As on desktop, a line sweeps in only when every call on it has just
        // arrived. Decided once, as the line first shows.
        _sweepsIn = State(initialValue: calls.allSatisfy { arrived.contains($0.id) })
    }

    private var lone: ACPToolCall? {
        ToolRendering.showsRunSummary(calls) ? nil : calls.first
    }

    private var railCalls: [ACPToolCall] {
        calls.filter(ToolRendering.hasToolCallDetail)
    }

    private var expandable: Bool {
        lone.map(ToolRendering.hasOpenableDetails) ?? !railCalls.isEmpty
    }

    private var effectiveOpen: Bool {
        let revealForFind = findHighlight != nil &&
            containsFindQuery(ToolRendering.searchableText(calls: calls), highlight: findHighlight)
        return (open || revealForFind) && expandable
    }

    var body: some View {
        let label = ToolRendering.toolRunLabel(calls)
        let meta = lone.map { ToolRendering.presentation(for: $0).meta } ?? ""
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard expandable else {
                    return
                }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    open = !effectiveOpen
                }
            } label: {
                ActivityRowLabel(
                    icon: ToolRendering.runIcon(calls),
                    pluginIcon: calls.first?.pluginCall?.icon,
                    title: label,
                    findHighlight: findHighlight,
                    meta: meta,
                    failed: lone.map(ToolRendering.isFailed) ?? false,
                    running: active && calls.contains { ToolRendering.isRunningToolStatus($0.status) },
                    expandable: expandable,
                    open: effectiveOpen,
                    sweepsIn: sweepsIn,
                    sweptFrom: sweptFrom
                )
            }
            .buttonStyle(.plain)
            .disabled(!expandable)
            .toolSweepCovers()
            .accessibilityLabel(label)
            .accessibilityValue([meta, expandable ? (effectiveOpen ? "Expanded" : "Collapsed") : ""]
                .filter { !$0.isEmpty }
                .joined(separator: ", "))
            .accessibilityIdentifier("tool-run-\(calls.first?.id ?? "empty")")
            .onChange(of: label) { previous, current in
                guard calls.count > 1, let call = calls.last, arrived.contains(call.id) else { return }
                // The first summary replaces the lone action. Later phrases
                // can share a prefix with the summary already on screen.
                sweptFrom = current.hasPrefix("\(previous), ") ? previous : ""
            }

            if effectiveOpen {
                let detailHighlight = findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                    in: "\(label) \(meta)", highlight: findHighlight
                ))
                Group {
                    if let lone {
                        ToolCallDetails(call: lone, findHighlight: detailHighlight, onOpenWebURL: onOpenWebURL)
                            .padding(.leading, ActivityRowMetrics.detailIndent)
                    } else {
                        rail(findHighlight: detailHighlight)
                    }
                }
                .padding(.bottom, 4)
                .transition(.opacity)
            }
        }
    }

    private func rail(findHighlight: TextFindHighlight?) -> some View {
        let highlights = toolFindHighlights(
            railCalls.map { ($0.id, ToolRendering.searchableText(call: $0)) },
            startingAt: findHighlight
        )
        return ZStack(alignment: .topLeading) {
            // Through the middle of the calls' glyph circles, which cover it.
            Rectangle()
                .fill(JazTheme.border.opacity(0.75))
                .frame(width: 1)
                .padding(.vertical, 16)
                .offset(x: railCircleSize / 2 - 0.5)

            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(railCalls) { call in
                    ToolCallRailRow(
                        call: call,
                        active: active,
                        findHighlight: highlights[call.id],
                        onOpenWebURL: onOpenWebURL,
                        open: Binding(
                            get: { openCallIDs.contains(call.id) },
                            set: { isOpen in
                                if isOpen {
                                    openCallIDs.insert(call.id)
                                } else {
                                    openCallIDs.remove(call.id)
                                }
                            }
                        )
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// One call on a run's rail: its category glyph in a circle, its action, and
/// its details when opened, as desktop's detail row.
private struct ToolCallRailRow: View {
    var call: ACPToolCall
    var active: Bool
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void
    @Binding var open: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = ActivityRowMetrics.railLabelSize
    @ScaledMetric(relativeTo: .caption) private var metaSize = ActivityRowMetrics.metaSize
    @ScaledMetric(relativeTo: .subheadline) private var symbolSize = ActivityRowMetrics.railSymbolSize
    @ScaledMetric(relativeTo: .subheadline) private var circleSize = ActivityRowMetrics.railCircleSize
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = ActivityRowMetrics.railRowHeight

    var body: some View {
        let presentation = ToolRendering.presentation(for: call)
        let failed = ToolRendering.isFailed(call)
        let expandable = ToolRendering.hasOpenableDetails(call)
        let effectiveOpen = (open || containsFindQuery(ToolRendering.searchableText(call: call), highlight: findHighlight))
            && expandable
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard expandable else {
                    return
                }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    open = !effectiveOpen
                }
            } label: {
                HStack(spacing: 6) {
                    ActivityIcon(fallback: presentation.category.icon, pluginIcon: call.pluginCall?.icon, size: symbolSize)
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: circleSize, height: circleSize)
                        .background(JazTheme.bg, in: Circle())
                    // A failure with no "failed" beside it says so in its colour.
                    Text(highlightedInlineText(
                        presentation.label,
                        font: JazFont.ui(labelSize),
                        color: failed && presentation.meta.isEmpty ? JazTheme.danger : JazTheme.ink2,
                        findHighlight: findHighlight
                    ))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    if expandable {
                        LucideGlyph(icon: .chevronRight, size: symbolSize)
                            .foregroundStyle(JazTheme.ink3)
                            .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                    }
                    if !presentation.meta.isEmpty {
                        Text(highlightedInlineText(
                            presentation.meta,
                            font: JazFont.ui(metaSize),
                            color: failed ? JazTheme.danger : JazTheme.ink3,
                            findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                                in: presentation.label, highlight: findHighlight
                            ))
                        ))
                        .monospacedDigit()
                        .fixedSize()
                    }
                    if active && ToolRendering.isRunningToolStatus(call.status) {
                        LucideSpinner(size: symbolSize)
                            .foregroundStyle(JazTheme.ink3)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!expandable)
            .accessibilityLabel(presentation.label)
            .accessibilityValue([presentation.meta, expandable ? (effectiveOpen ? "Expanded" : "Collapsed") : ""]
                .filter { !$0.isEmpty }
                .joined(separator: ", "))
            .accessibilityIdentifier("tool-call-\(call.id)")

            if effectiveOpen {
                ToolCallDetails(
                    call: call,
                    findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                        in: "\(presentation.label) \(presentation.meta)", highlight: findHighlight
                    )),
                    onOpenWebURL: onOpenWebURL
                )
                .padding(.leading, ActivityRowMetrics.railDetailIndent)
                .padding(.bottom, 6)
                .transition(.opacity)
            }
        }
    }
}

/// What opening a call shows: its result preview or diff, then its raw input
/// and output.
private struct ToolCallDetails: View {
    var call: ACPToolCall
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void

    var body: some View {
        let presentation = ToolRendering.presentation(for: call)
        VStack(alignment: .leading, spacing: 4) {
            ToolHumanPreview(call: call, presentation: presentation, onOpenWebURL: onOpenWebURL)
            if ToolRendering.hasRawDetails(call) {
                ToolRawDetailsView(input: call.rawInput, output: presentation.output, findHighlight: findHighlight)
            }
        }
    }
}

extension ToolRendering.Category {
    /// Desktop's glyph for a call of this category on a run's rail.
    var icon: LucideIcon {
        switch self {
        case .agent: .bot
        case .command: .squareTerminal
        case .edit: .filePenLine
        case .image: .image
        case .read: .fileText
        case .search, .webSearch: .search
        case .mcp: .layoutDashboard
        case .tool: .circleEllipsis
        case .webFetch: .globe
        }
    }
}

extension ToolRendering {
    /// Desktop's glyph for a run: the first of these its calls fall under.
    static func runIcon(_ calls: [ACPToolCall]) -> LucideIcon {
        let categories = Set(calls.map(category(for:)))
        if categories.contains(.edit) { return .filePenLine }
        if categories.contains(.read) { return .folderOpen }
        if categories.contains(.command) { return .squareTerminal }
        if categories.contains(.webFetch) || categories.contains(.webSearch) { return .globe }
        if categories.contains(.search) { return .search }
        if categories.contains(.image) { return .image }
        if categories.contains(.agent) { return .bot }
        if categories.contains(.mcp) { return .layoutDashboard }
        return .circleEllipsis
    }
}
