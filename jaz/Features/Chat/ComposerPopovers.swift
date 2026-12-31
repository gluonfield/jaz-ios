import SwiftUI

private struct ComposerPopoverAnchor {
    var bounds: Anchor<CGRect>
    var panel: ComposerMentionPanel
    var dismiss: () -> Void
}

private struct ComposerPopover: PreferenceKey {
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

    func composerPopover(_ panel: ComposerMentionPanel?, dismiss: @escaping () -> Void) -> some View {
        anchorPreference(key: ComposerPopover.self, value: .bounds) { anchor in
            panel.map { ComposerPopoverAnchor(bounds: anchor, panel: $0, dismiss: dismiss) }
        }
    }
}

private struct ComposerPopoverLayer: View {
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorScheme) private var scheme
    var popover: ComposerPopoverAnchor
    var anchor: CGRect
    var size: CGSize

    var body: some View {
        let edge: CGFloat = 12
        let width = min(max(0, size.width - 2 * edge), anchor.width)
        let anchorLeading = direction == .leftToRight ? anchor.minX : size.width - anchor.maxX
        let leading = min(max(edge, anchorLeading), max(edge, size.width - width - edge))
        let above = anchor.minY >= 124 || anchor.minY >= size.height - anchor.maxY
        let boundary = above
            ? min(anchor.minY - 10, size.height - edge)
            : max(anchor.maxY + 10, edge)
        let availableHeight = max(0, above ? boundary - edge : size.height - boundary - edge)

        ZStack(alignment: above ? .bottomLeading : .topLeading) {
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .frame(height: max(0, above ? anchor.minY : size.height - anchor.maxY))
                .frame(maxHeight: .infinity, alignment: above ? .top : .bottom)
                .onTapGesture(perform: popover.dismiss)
                .accessibilityHidden(true)

            popover.panel
                .frame(maxHeight: min(268, availableHeight))
                .composerGlass(radius: 25, scheme: scheme)
                .frame(width: width)
                .accessibilityAction(.escape, popover.dismiss)
                .padding(.leading, leading)
                .padding(above ? .bottom : .top, above ? size.height - boundary : boundary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: above ? .bottomLeading : .topLeading)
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
