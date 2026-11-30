import SwiftUI
import UIKit

/// What the system's context menu offers for a pressed message: a row of
/// quick reactions, then the actions on its words.
struct MessageActionMenu: View {
    var target: MessageInteractionTarget
    var context: MessageInteractionContext
    var copied: () -> Void

    /// The six a palette row has room for.
    private static let quickReactions = ["❤️", "👍", "👎", "‼️", "😂", "✅"]

    var body: some View {
        if let botActions = context.botActions, botActions.canReact(to: target) {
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
        if !target.text.isEmpty {
            if let reply = context.botActions?.reply(for: target) {
                Button {
                    context.state.beginReply(reply)
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
            }
            Button {
                UIPasteboard.general.string = target.text
                copied()
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            Button {
                context.state.selection = .init(text: target.text)
            } label: {
                Label("Select Text", systemImage: "selection.pin.in.out")
            }
        }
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
