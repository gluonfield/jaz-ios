import SwiftUI

struct ToolHumanPreview: View {
    var call: ACPToolCall
    var presentation: ToolRendering.Presentation
    var onOpenWebURL: (URL) -> Void

    @ViewBuilder
    var body: some View {
        if let preview = presentation.preview {
            switch preview {
            case let .webResults(total, items):
                ToolWebPreview(
                    results: items,
                    accessibilityLabel: "\(total) search results; showing \(items.count)",
                    onOpenWebURL: onOpenWebURL
                )
            case let .webFetch(result):
                ToolWebPreview(
                    results: [result],
                    accessibilityLabel: "Visited \(result.title)",
                    onOpenWebURL: onOpenWebURL
                )
            }
        }

        let diffs = ToolRendering.diffContent(call)
        if presentation.category == .edit, !diffs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(diffs.enumerated()), id: \.offset) { _, diff in
                    ToolDiffPreview(content: diff)
                }
            }
        }
    }
}

private struct ToolWebPreview: View {
    var results: [ToolRendering.WebResult]
    var accessibilityLabel: String
    var onOpenWebURL: (URL) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = 12.5
    @ScaledMetric(relativeTo: .caption) private var domainSize = 11

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(results) { result in
                Button {
                    guard let url = URL(string: result.url) else { return }
                    onOpenWebURL(url)
                } label: {
                    HStack(spacing: 8) {
                        FaviconView(url: URL(string: result.url))
                        Text(result.title.isEmpty ? ToolRendering.domain(result.url) : result.title)
                            .font(JazFont.ui(titleSize))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 6)
                        let domain = ToolRendering.domain(result.url)
                        if !dynamicTypeSize.isAccessibilitySize,
                           !domain.isEmpty, domain.lowercased() != result.title.lowercased() {
                            Text(domain)
                                .font(JazFont.ui(domainSize))
                                .foregroundStyle(JazTheme.ink3)
                                .lineLimit(1)
                        }
                        Image(systemName: "arrow.up.right")
                            .font(.jazSystem(9, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(result.title)
                .accessibilityHint(result.url)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border.opacity(0.5), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct ToolDiffPreview: View {
    var content: ACPToolContent

    private var diff: CompactToolDiff {
        CompactToolDiff(old: content.oldText ?? "", new: content.newText ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "doc.text")
                    .font(.jazSystem(10))
                    .foregroundStyle(JazTheme.ink3)
                Text(content.path.nilIfBlank ?? "edit")
                    .font(JazFont.mono(10.5))
                    .foregroundStyle(JazTheme.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text("+\(diff.added.count)")
                    .foregroundStyle(JazTheme.ok)
                Text("−\(diff.removed.count)")
                    .foregroundStyle(JazTheme.danger)
            }
            .font(JazFont.mono(10))
            .monospacedDigit()
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(JazTheme.surface)

            if !diff.removed.isEmpty || !diff.added.isEmpty {
                Divider().overlay(JazTheme.border.opacity(0.7))
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(diff.removed.prefix(40).enumerated()), id: \.offset) { _, line in
                            ToolDiffLine(prefix: "−", text: line, color: JazTheme.danger, fill: JazTheme.dangerSoft.opacity(0.42))
                        }
                        ForEach(Array(diff.added.prefix(40).enumerated()), id: \.offset) { _, line in
                            ToolDiffLine(prefix: "+", text: line, color: JazTheme.ok, fill: JazTheme.ok.opacity(0.09))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.bg)
        )
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }
}

private struct ToolDiffLine: View {
    var prefix: String
    var text: String
    var color: Color
    var fill: Color

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(prefix)
                .foregroundStyle(color)
            Text(text.isEmpty ? " " : text)
                .foregroundStyle(JazTheme.ink2)
        }
        .font(JazFont.mono(10))
        .padding(.horizontal, 8)
        .padding(.vertical, 1.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill)
    }
}

private struct CompactToolDiff {
    var removed: [String]
    var added: [String]

    init(old: String, new: String) {
        let oldLines = old.components(separatedBy: "\n")
        let newLines = new.components(separatedBy: "\n")
        var prefix = 0
        while prefix < oldLines.count,
              prefix < newLines.count,
              oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < oldLines.count - prefix,
              suffix < newLines.count - prefix,
              oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }
        removed = Array(oldLines[prefix..<(oldLines.count - suffix)])
        added = Array(newLines[prefix..<(newLines.count - suffix)])
    }
}

struct ToolRawDetailsView: View {
    var input: JSONValue?
    var output: JSONValue?
    var findHighlight: TextFindHighlight?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let input {
                ToolRawField(label: "Input", value: input, findHighlight: findHighlight)
            }
            if input != nil, output != nil {
                Divider().overlay(JazTheme.border.opacity(0.6))
            }
            if let output {
                ToolRawField(
                    label: "Output",
                    value: output,
                    findHighlight: findHighlight?.offset(by: TextFindHighlighter.occurrenceCount(
                        in: input.map(ToolRendering.formattedValue) ?? "", highlight: findHighlight
                    ))
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface.opacity(0.6))
        )
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border.opacity(0.55), lineWidth: 0.5)
        )
    }
}

private struct ToolRawField: View {
    var label: String
    var value: JSONValue
    var findHighlight: TextFindHighlight?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(JazFont.ui(9, weight: .medium))
                .tracking(0.8)
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 9)
                .padding(.top, 7)
            ScrollView([.horizontal, .vertical]) {
                Text(renderedText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9)
                    .padding(.bottom, 8)
            }
            .frame(maxHeight: 240)
        }
    }

    private var renderedText: AttributedString {
        let text = ToolRendering.formattedValue(value)
        var attributed = AttributedString(text)
        attributed.font = JazFont.mono(10)
        attributed.foregroundColor = JazTheme.ink2
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

private extension Optional where Wrapped == String {
    var nilIfBlank: String? {
        guard let value = self?.trimmed, !value.isEmpty else { return nil }
        return value
    }
}

