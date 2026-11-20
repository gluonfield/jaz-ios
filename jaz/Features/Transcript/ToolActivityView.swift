import SwiftUI

struct ToolRunDisclosure: View {
    var calls: [ACPToolCall]
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void = { _ in }

    @Environment(\.arrivedToolIDs) private var arrivedToolIDs

    var body: some View {
        let groups = ToolRendering.activityGroups(calls)
        let highlights = findHighlight == nil ? [:] : toolFindHighlights(
            groups.map { ($0.id, ToolRendering.searchableText(calls: $0.calls)) },
            startingAt: findHighlight
        )
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                ToolGroupDisclosure(
                    calls: group.calls,
                    active: active && group.id == groups.last?.id,
                    findHighlight: highlights[group.id],
                    arrived: arrivedToolIDs,
                    onOpenWebURL: onOpenWebURL
                )
            }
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

/// A run of tool calls as desktop's activity log shows it: one line that
/// grows in place ("Ran a command", then "Ran commands"), opening onto each
/// call along a rail. A lone call of no known category is its own line,
/// opening straight onto its details.
private struct ToolGroupDisclosure: View {
    var calls: [ACPToolCall]
    var active: Bool
    var findHighlight: TextFindHighlight?
    /// Calls that have just arrived during the turn.
    var arrived: Set<String>
    var onOpenWebURL: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var railOffset: CGFloat = 9.5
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
                    symbol: lone.map { ToolRendering.category(for: $0).symbolName } ?? ToolRendering.runSymbol(calls),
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
                // A call joining the line mid-turn sweeps in just the phrase it
                // adds, ending any entrance still under way.
                guard current.hasPrefix("\(previous), "),
                      let call = calls.last,
                      arrived.contains(call.id)
                else { return }
                sweptFrom = previous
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
            Rectangle()
                .fill(JazTheme.border.opacity(0.75))
                .frame(width: 1)
                .padding(.vertical, 16)
                .offset(x: railOffset)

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
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 13
    @ScaledMetric(relativeTo: .caption) private var metaSize = ActivityRowMetrics.metaSize
    @ScaledMetric(relativeTo: .subheadline) private var iconSize = 11
    @ScaledMetric(relativeTo: .subheadline) private var chevronSize = ActivityRowMetrics.chevronSize
    @ScaledMetric(relativeTo: .subheadline) private var circleSize = 20
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = 36

    var body: some View {
        let presentation = ToolRendering.presentation(for: call)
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
                    Image(systemName: presentation.category.symbolName)
                        .font(.jazSystem(iconSize, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: circleSize, height: circleSize)
                        .background(JazTheme.bg, in: Circle())
                        .accessibilityHidden(true)
                    Text(highlightedInlineText(
                        presentation.label,
                        font: JazFont.ui(labelSize),
                        color: JazTheme.ink2,
                        findHighlight: findHighlight
                    ))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    if expandable {
                        Image(systemName: "chevron.right")
                            .font(.jazSystem(chevronSize, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                            .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    if !presentation.meta.isEmpty {
                        Text(highlightedInlineText(
                            presentation.meta,
                            font: JazFont.ui(metaSize),
                            color: ToolRendering.isFailed(call) ? JazTheme.danger : JazTheme.ink3,
                            findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                                in: presentation.label, highlight: findHighlight
                            ))
                        ))
                        .monospacedDigit()
                        .fixedSize()
                    }
                    if active && ToolRendering.isRunningToolStatus(call.status) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(JazTheme.ink3)
                            .accessibilityLabel("Running")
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
                .padding(.leading, ActivityRowMetrics.detailIndent)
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

private extension ToolRendering.Category {
    /// Desktop's category icons, as SF Symbols.
    var symbolName: String {
        switch self {
        case .agent: "person.2"
        case .command: "apple.terminal"
        case .edit: "square.and.pencil"
        case .image: "photo"
        case .read: "doc.text"
        case .search, .webSearch: "magnifyingglass"
        case .tool: "ellipsis.circle"
        case .webFetch: "globe"
        }
    }
}

private extension ToolRendering {
    /// The icon desktop puts on a run of calls: the most telling category wins.
    static func runSymbol(_ calls: [ACPToolCall]) -> String {
        let categories = Set(calls.map(category(for:)))
        if categories.contains(.agent) { return Category.agent.symbolName }
        if categories.contains(.edit) { return Category.edit.symbolName }
        if categories.contains(.read) { return "folder" }
        if categories.contains(.command) { return Category.command.symbolName }
        if categories.contains(.webFetch) || categories.contains(.webSearch) { return Category.webFetch.symbolName }
        if categories.contains(.search) { return Category.search.symbolName }
        if categories.contains(.image) { return Category.image.symbolName }
        return Category.tool.symbolName
    }
}
