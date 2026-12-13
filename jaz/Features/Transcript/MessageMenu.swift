import SwiftUI
import UIKit

enum MessageLift {
    case bubble
    case page
}

/// iOS animates from the bounds of the menu source. Bound long posts to
/// the reading position, with room for a pan to cancel the highlight.
struct MessageMenu<Content: View, Menu: View>: View {
    let lift: MessageLift
    let content: Content
    @ViewBuilder var menu: () -> Menu

    @State private var slice = Slice()
    @Environment(\.self) private var environment

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, -slice.outside.top)
            .padding(.bottom, -slice.outside.bottom)
            .contentShape(.interaction, Rectangle())
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: lift == .bubble ? JazTheme.radiusBubble : 0))
            .contextMenu(menuItems: menu) {
                content
                    .environment(\.self, environment)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: slice.width)
                    .padding(.top, -slice.preview.top)
                    .padding(.bottom, -slice.preview.bottom)
                    .clipped()
            }
            .padding(slice.outside)
            .onGeometryChange(for: Slice.self, of: Slice.init) { slice = $0 }
    }

    private nonisolated struct Slice: Equatable {
        var width: CGFloat?
        var outside = EdgeInsets()
        var preview = EdgeInsets()

        init() {}

        init(_ geometry: GeometryProxy) {
            width = geometry.size.width
            guard let viewport = geometry.bounds(of: .scrollView(axis: .vertical)),
                  viewport.height > 0, geometry.size.height > viewport.height * 2 / 3 else { return }
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let visible = bounds.intersection(viewport)
            guard !visible.isEmpty else { return }
            let margin = viewport.height / 2
            let trim = max(0, visible.height - viewport.height * 2 / 3) / 2
            let top = visible.minY
            let bottom = bounds.maxY - visible.maxY
            outside = EdgeInsets(top: floor(max(0, top - margin)), leading: 0, bottom: floor(max(0, bottom - margin)), trailing: 0)
            preview = EdgeInsets(top: floor(top + trim), leading: 0, bottom: floor(bottom + trim), trailing: 0)
        }
    }
}

/// The bot chat's quick reactions in the native message menu.
struct MessageReactionPalette: View {
    let target: MessageInteractionTarget
    let botActions: BotMessageActions

    private static let quickReactions = ["❤️", "👍", "👎", "😂", "‼️", "✅"]

    var body: some View {
        let given = botActions.reactions(for: target).filter(\.reactedByMe).map(\.emoji)
        ControlGroup {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                // A toggle, so the palette marks the emoji already given.
                Toggle(isOn: Binding(get: { given.contains(emoji) }, set: { _ in botActions.toggle(target, emoji) })) {
                    Label {
                        Text(emoji)
                    } icon: {
                        Image(uiImage: .emoji(emoji))
                    }
                }
            }
        }
        .controlGroupStyle(.palette)
        // A palette keeps its menu open for another pick; a reaction is one tap.
        .menuActionDismissBehavior(.enabled)
    }
}

private extension UIImage {
    /// An emoji as the picture a menu's palette draws. A menu tints a
    /// symbol, and shows an emoji only as an image that keeps its own colours.
    static func emoji(_ emoji: String) -> UIImage {
        let text = NSAttributedString(string: emoji, attributes: [.font: UIFont.systemFont(ofSize: 21)])
        return UIGraphicsImageRenderer(size: text.size()).image { _ in
            text.draw(at: .zero)
        }.withRenderingMode(.alwaysOriginal)
    }
}
