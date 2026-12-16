import AppIntents
import SwiftUI
import WidgetKit

struct ArtifactWidgetView: View {
    let snapshot: ArtifactSnapshot
    let sourceID: String
    let family: WidgetFamily
    var link: URL?
    var offline = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let compact: WidgetFamily = family == .systemLarge ? .systemMedium : .systemSmall
        let variant = typeSize.isAccessibilitySize ? compact : family
        VStack(alignment: .leading, spacing: 4) {
            NodeView(node: snapshot.widget.root(for: variant), widget: self)
            if offline {
                Label("Offline", systemImage: "wifi.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tint(scheme == .dark ? Color(red: 1, green: 0.7, blue: 0.43) : Color(red: 0.68, green: 0.3, blue: 0.09))
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .monospacedDigit()
    }
}

private struct NodeView: View {
    let node: ArtifactNode
    let widget: ArtifactWidgetView
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.redactionReasons) private var redaction

    private var snapshot: ArtifactSnapshot { widget.snapshot }

    var body: some View {
        if node.privacySensitive == true {
            if redaction.contains(.privacy) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(.primary.opacity(0.1))
                    .frame(height: 18)
                    .accessibilityHidden(true)
            } else {
                content.privacySensitive()
            }
        } else {
            content
        }
    }

    @ViewBuilder private var contents: some View {
        let children = node.children ?? []
        ForEach(children.indices, id: \.self) { index in
            NodeView(node: children[index], widget: widget)
        }
    }

    @ViewBuilder private var content: some View {
        switch node.type {
        case .hstack, .vstack, .list:
            let reflow = typeSize.isAccessibilitySize && node.children?.contains { [.list, .vstack, .button].contains($0.type) } == true
            let gap = CGFloat(node.spacing ?? 8)
            if node.type == .hstack && !reflow {
                HStack(spacing: gap) { contents }
            } else {
                VStack(alignment: .leading, spacing: gap) { contents }
            }
        case .text:
            Text(verbatim: node.text ?? "")
                .font(textFont)
                .foregroundStyle(.primary.opacity(node.style == .caption ? 0.68 : 1))
                .lineLimit(node.style == .body || node.style == nil ? 2 : 1)
        case .metric:
            if let value = snapshot.value(node) { metric(value).invalidatableContent() }
        case .progress:
            if let value = snapshot.value(node), let goal = node.goal, goal > 0 {
                let ratio = min(1, max(0, CGFloat(value) / CGFloat(goal)))
                GeometryReader { rail in
                    Capsule().fill(.primary.opacity(0.12))
                    Capsule().fill(.tint).frame(width: rail.size.width * ratio)
                }
                .frame(height: 6)
                .invalidatableContent()
                .accessibilityElement()
                .accessibilityLabel("Progress")
                .accessibilityValue(Double(ratio).formatted(.percent))
            }
        case .chart, .sparkline:
            if let samples = node.values, samples.count > 1 {
                HistoryPlot(samples: samples, line: node.type == .sparkline)
            }
        case .checkbox, .toggle:
            if let value = snapshot.value(node) {
                control(.toggle) { check(value == 1).invalidatableContent() }
                    .accessibilityValue(value == 1 ? "On" : "Off")
            }
        case .button:
            if let action = node.action {
                switch action {
                case .open:
                    if let link = widget.link { Link(destination: link) { buttonLabel } }
                case .review:
                    if let link = snapshot.reviewLink(from: widget.link) { Link(destination: link) { buttonLabel } }
                default:
                    control(action) { buttonLabel }
                }
            }
        case .spacer:
            Spacer(minLength: 0)
        case .divider:
            Divider()
        case .symbol:
            if let name = node.name {
                Image(systemName: name).foregroundStyle(.tint).accessibilityHidden(true)
            }
        }
    }

    private var textFont: Font {
        switch node.style {
        case .title: .title2.bold()
        case .headline: .headline
        case .caption: .caption.weight(.medium)
        default: .subheadline
        }
    }

    @ViewBuilder private func metric(_ value: Int) -> some View {
        if let field = node.field, let choices = snapshot.widget.fields?[field]?.choices {
            if choices.indices.contains(value) {
                Text(verbatim: choices[value]).font(.title2.bold())
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value, format: .number).font(.largeTitle.bold())
                if let unit = node.unit { Text(verbatim: unit).foregroundStyle(.primary.opacity(0.68)) }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func control(_ action: ArtifactAction, @ViewBuilder label: () -> some View) -> some View {
        if let field = node.field, !widget.offline, snapshot.canTap(action, field: field) {
            let intent = UpdateArtifact(sourceID: widget.sourceID, snapshot: snapshot, field: field, action: action)
            Button(intent: intent, label: label).buttonStyle(.plain)
        } else {
            label().opacity(0.5)
        }
    }

    private var buttonLabel: some View {
        Text(verbatim: node.text ?? "")
            .fontWeight(.semibold)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(.primary, in: Capsule())
            .frame(minHeight: 40)
            .contentShape(Rectangle())
    }

    private func check(_ checked: Bool) -> some View {
        HStack(spacing: 9) {
            if node.type == .checkbox {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(checked ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.45)))
                Text(verbatim: node.text ?? "")
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .strikethrough(checked)
                    .foregroundStyle(.primary.opacity(checked ? 0.65 : 1))
            } else {
                Text(verbatim: node.text ?? "")
                Spacer()
                Capsule()
                    .fill(checked ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.22)))
                    .frame(width: 44, height: 26)
                    .overlay(alignment: checked ? .trailing : .leading) {
                        Circle().fill(.white).padding(3)
                    }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct HistoryPlot: View {
    let samples: [Int]
    let line: Bool

    var body: some View {
        let peak = CGFloat(max(1, samples.max() ?? 0))
        GeometryReader { plot in
            if line {
                Path { path in
                    for (index, sample) in samples.enumerated() {
                        let x = plot.size.width * CGFloat(index) / CGFloat(samples.count - 1)
                        let y = plot.size.height * (1 - CGFloat(sample) / peak)
                        let point = CGPoint(x: x, y: y)
                        if index == 0 {
                            path.move(to: point)
                        } else {
                            path.addLine(to: point)
                        }
                    }
                }
                .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            } else {
                let labels = samples.count <= 7 && plot.size.height > 55 && plot.size.width / CGFloat(samples.count) >= 20
                HStack(alignment: .bottom, spacing: min(6, plot.size.width / CGFloat(samples.count * 3))) {
                    ForEach(samples.indices, id: \.self) { index in
                        let value = samples[index]
                        VStack(spacing: 4) {
                            if labels {
                                Text(value, format: .number).font(.caption2)
                            }
                            RoundedRectangle(cornerRadius: 4)
                                .fill(.tint)
                                .opacity(CGFloat(value) == peak ? 1 : 0.5)
                                .frame(height: max(0, plot.size.height - (labels ? 22 : 0)) * CGFloat(value) / peak)
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(samples.map(String.init).joined(separator: ", "))
    }
}
