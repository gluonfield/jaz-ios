import SwiftUI

private struct ComposerPopoverAnchor {
    var bounds: Anchor<CGRect>
    var kind: ComposerPopover.Kind
    var dismiss: () -> Void
}

private struct ComposerPopover: PreferenceKey {
    enum Kind {
        case sources((ComposerSourceMenu.Entry) -> Void)
        case mentions(ComposerMentionPanel)
    }

    static var defaultValue: ComposerPopoverAnchor? { nil }

    static func reduce(value: inout ComposerPopoverAnchor?, nextValue: () -> ComposerPopoverAnchor?) {
        value = nextValue() ?? value
    }
}

extension View {
    func composerPopoverHost() -> some View {
        overlayPreferenceValue(ComposerPopover.self) { popover in
            if let popover {
                GeometryReader { geometry in
                    ComposerPopoverLayer(popover: popover, anchor: geometry[popover.bounds], size: geometry.size)
                }
            }
        }
    }

    func composerPopover(
        sources: ((ComposerSourceMenu.Entry) -> Void)?,
        mentions: ComposerMentionPanel?,
        dismiss: @escaping () -> Void
    ) -> some View {
        anchorPreference(key: ComposerPopover.self, value: .bounds) { anchor in
            let kind: ComposerPopover.Kind? = sources.map(ComposerPopover.Kind.sources)
                ?? mentions.map(ComposerPopover.Kind.mentions)
            return kind.map { ComposerPopoverAnchor(bounds: anchor, kind: $0, dismiss: dismiss) }
        }
    }
}

private struct ComposerPopoverLayer: View {
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    var popover: ComposerPopoverAnchor
    var anchor: CGRect
    var size: CGSize

    var body: some View {
        let sources = if case .sources = popover.kind { true } else { false }
        let edge: CGFloat = 12
        let width = min(max(0, size.width - 2 * edge), sources ? (typeSize.isAccessibilitySize ? 330 : 278) : anchor.width)
        let anchorLeading = direction == .leftToRight ? anchor.minX : size.width - anchor.maxX
        let leading = min(max(edge, anchorLeading), max(edge, size.width - width - edge))
        let above = anchor.minY >= 124 || anchor.minY >= size.height - anchor.maxY
        let boundary = above
            ? min(anchor.minY + (sources ? 32 : -10), size.height - edge)
            : max(anchor.maxY + 10, edge)
        let availableHeight = max(0, above ? boundary - edge : size.height - boundary - edge)

        ZStack(alignment: above ? .bottomLeading : .topLeading) {
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .frame(height: sources ? size.height : max(0, above ? anchor.minY : size.height - anchor.maxY))
                .frame(maxHeight: .infinity, alignment: sources || above ? .top : .bottom)
                .onTapGesture(perform: popover.dismiss)
                .accessibilityHidden(true)

            panel(availableHeight: availableHeight)
                .frame(width: width)
                .accessibilityAction(.escape, popover.dismiss)
                .padding(.leading, leading)
                .padding(above ? .bottom : .top, above ? size.height - boundary : boundary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: above ? .bottomLeading : .topLeading)
    }

    @ViewBuilder
    private func panel(availableHeight: CGFloat) -> some View {
        switch popover.kind {
        case .sources(let choose):
            ComposerSourceMenu(choose: choose)
                .frame(maxHeight: min(292, availableHeight))
                .composerGlass(radius: 44, scheme: scheme)
        case .mentions(let panel):
            panel
                .frame(maxHeight: min(268, availableHeight))
                .composerGlass(radius: 25, scheme: scheme)
        }
    }
}

private extension View {
    func composerGlass(radius: CGFloat, scheme: ColorScheme) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return clipShape(shape)
            .background(.regularMaterial, in: shape)
            .background((scheme == .dark ? Color.black : .white).opacity(0.25), in: shape)
            .overlay {
                shape.strokeBorder(.primary.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.23 : 0.12), radius: 20, y: 8)
    }
}

struct ComposerSourceMenu: View {
    enum Entry: CaseIterable {
        case camera, photos, files, plugins

        var source: AttachmentSource? {
            switch self {
            case .camera: .camera
            case .photos: .photos
            case .files: .files
            case .plugins: nil
            }
        }

        var title: String {
            switch self {
            case .camera: "Camera"
            case .photos: "Photos"
            case .files: "Files"
            case .plugins: "Plugins"
            }
        }

        var icon: String {
            switch self {
            case .camera: "camera"
            case .photos: "photo"
            case .files: "paperclip"
            case .plugins: "powerplug"
            }
        }
    }

    var choose: (Entry) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add to message")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Entry.allCases, id: \.self) { entry in
                Button {
                    choose(entry)
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: entry.icon)
                            .font(.title3.weight(.medium))
                            .frame(width: 44, height: 44)
                            .background(.primary.opacity(0.09), in: .circle)
                            .accessibilityHidden(true)
                        Text(entry.title)
                            .font(.title3)
                    }
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, minHeight: 67, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(.vertical, 12)
        .foregroundStyle(JazTheme.ink)
    }
}
