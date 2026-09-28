import SwiftUI

struct ToolRunDisclosure: View {
    var calls: [ACPToolCall]
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void = { _ in }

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

private struct ToolGroupDisclosure: View {
    var calls: [ACPToolCall]
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 13
    @State private var open = false
    @State private var expandedCallIDs: Set<String> = []

    private var detailCalls: [ACPToolCall] {
        calls.filter(ToolRendering.hasToolCallDetail)
    }

    private var running: Bool {
        active && calls.contains { call in
            ToolRendering.isRunningToolStatus(call.status)
        }
    }

    private var revealForFind: Bool {
        guard findHighlight != nil else {
            return false
        }
        return containsFindQuery(ToolRendering.searchableText(calls: calls), highlight: findHighlight)
    }

    private var effectiveOpen: Bool {
        (open || revealForFind) && !detailCalls.isEmpty
    }

    var body: some View {
        if calls.count == 1, let call = calls.first {
            ToolCallDetailRow(
                call: call,
                active: active,
                findHighlight: findHighlight,
                onOpenWebURL: onOpenWebURL,
                open: expansion(for: call.id)
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    guard !detailCalls.isEmpty else {
                        return
                    }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        open = !effectiveOpen
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(highlightedInlineText(
                            ToolRendering.toolRunLabel(calls),
                            font: JazFont.ui(labelSize),
                            color: JazTheme.ink3,
                            findHighlight: findHighlight
                        ))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)
                            .liveShimmer(active: running)
                        if !detailCalls.isEmpty {
                            Image(systemName: "chevron.right")
                                .font(.jazSystem(10, weight: .semibold))
                                .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(JazTheme.ink3)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(detailCalls.isEmpty)
                .accessibilityLabel(ToolRendering.toolRunLabel(calls))
                .accessibilityValue(effectiveOpen ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("tool-run-\(calls.first?.id ?? "empty")")

                if effectiveOpen {
                    let highlights = findHighlight == nil ? [:] : toolFindHighlights(
                        detailCalls.map { ($0.id, ToolRendering.searchableText(call: $0)) },
                        startingAt: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                            in: ToolRendering.toolRunLabel(calls), highlight: findHighlight
                        ))
                    )
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(JazTheme.border.opacity(0.75))
                            .frame(width: 0.5)
                            .padding(.vertical, 16)
                            .offset(x: 10)

                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(detailCalls) { call in
                                ToolCallDetailRow(
                                    call: call,
                                    active: active,
                                    showsCategoryIcon: true,
                                    findHighlight: highlights[call.id],
                                    onOpenWebURL: onOpenWebURL,
                                    open: expansion(for: call.id)
                                )
                            }
                        }
                    }
                    .padding(.vertical, 2)
                    .transition(.opacity)
                }
            }
        }
    }

    private func expansion(for callID: String) -> Binding<Bool> {
        Binding(
            get: { expandedCallIDs.contains(callID) },
            set: { expanded in
                if calls.count == 1 {
                    open = expanded
                }
                if expanded {
                    expandedCallIDs.insert(callID)
                } else {
                    expandedCallIDs.remove(callID)
                }
            }
        )
    }

}

private struct ToolCallDetailRow: View {
    var call: ACPToolCall
    var active: Bool
    var showsCategoryIcon = false
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void
    @Binding var open: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 13
    @ScaledMetric(relativeTo: .caption) private var metadataSize = 11.5

    private var presentation: ToolRendering.Presentation {
        ToolRendering.presentation(for: call)
    }

    private var expandable: Bool {
        ToolRendering.hasRawDetails(call) ||
            presentation.preview != nil ||
            !ToolRendering.diffContent(call).isEmpty
    }

    private var revealForFind: Bool {
        guard findHighlight != nil else {
            return false
        }
        return containsFindQuery(ToolRendering.searchableText(call: call), highlight: findHighlight)
    }

    private var effectiveOpen: Bool {
        (open || revealForFind) && expandable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard expandable else {
                    return
                }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    open = !effectiveOpen
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if showsCategoryIcon {
                        Group {
                            if let symbolName = presentation.category.symbolName {
                                Image(systemName: symbolName)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(JazTheme.ink3)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: 20, height: 20)
                        .background(JazTheme.bg, in: Circle())
                        .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(highlightedInlineText(
                                presentation.label,
                                font: JazFont.ui(labelSize),
                                color: JazTheme.ink2,
                                findHighlight: findHighlight
                            ))
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                .multilineTextAlignment(.leading)
                                .liveShimmer(active: active && ToolRendering.isRunningToolStatus(call.status))
                            if expandable {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(JazTheme.ink3)
                                    .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                                    .accessibilityHidden(true)
                            }
                            if !dynamicTypeSize.isAccessibilitySize {
                                metadata
                            }
                            Spacer(minLength: 0)
                        }
                        if dynamicTypeSize.isAccessibilitySize {
                            metadata
                        }
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
                VStack(alignment: .leading, spacing: 4) {
                    ToolHumanPreview(
                        call: call,
                        presentation: presentation,
                        onOpenWebURL: onOpenWebURL
                    )
                    if ToolRendering.hasRawDetails(call) {
                        ToolRawDetailsView(
                            input: call.rawInput,
                            output: presentation.output,
                            findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                                in: "\(presentation.label) \(presentation.meta)", highlight: findHighlight
                            ))
                        )
                    }
                }
                .padding(.leading, showsCategoryIcon ? 27 : 0)
                .padding(.bottom, 4)
                .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private var metadata: some View {
        if !presentation.meta.isEmpty {
            Text(highlightedInlineText(
                presentation.meta,
                font: JazFont.ui(metadataSize),
                color: (call.status ?? "").trimmed.lowercased() == "failed" ? JazTheme.danger : JazTheme.ink3,
                findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                    in: presentation.label, highlight: findHighlight
                ))
            ))
                .monospacedDigit()
                .fixedSize()
        }
    }
}

private extension ToolRendering.Category {
    var symbolName: String? {
        switch self {
        case .agent: "person.2"
        case .command: "terminal"
        case .edit: "square.and.pencil"
        case .image: "photo"
        case .read: "doc.text"
        case .search, .webSearch: "magnifyingglass"
        case .tool: nil
        case .webFetch: "globe"
        }
    }
}
