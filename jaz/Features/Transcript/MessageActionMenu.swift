import SwiftUI
import UIKit

/// What the system's context menu offers for a pressed message: a row of
/// quick reactions, then the actions on its words.
struct MessageActionMenu: View {
    var target: MessageInteractionTarget
    var context: MessageInteractionContext
    var copied: () -> Void

    static let quickReactions = ["❤️", "👍", "👎", "‼️", "😂", "✅"]

    var body: some View {
        if context.canReact(to: target) {
            let given = context.reactions(for: target).filter(\.reactedByMe).map(\.emoji)
            ControlGroup {
                ForEach(Self.quickReactions, id: \.self) { emoji in
                    Toggle(isOn: Binding(get: { given.contains(emoji) }, set: { _ in context.toggle(target, emoji) })) {
                        Label {
                            Text(emoji)
                        } icon: {
                            Image(uiImage: MessageEmojiGlyph.image(emoji))
                        }
                    }
                }
            }
            .controlGroupStyle(.palette)
            // A palette keeps its menu open for another pick; a reaction is one tap.
            .menuActionDismissBehavior(.enabled)
            // The palette has room for six; any other emoji is a row below it.
            Button {
                context.state.sheet = .emoji(target)
            } label: {
                Label("Add Reaction", systemImage: "plus")
            }
        }
        if !target.text.isEmpty {
            if context.canReply, target.reply != nil {
                Button {
                    context.reply(to: target)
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
                context.state.sheet = .selection(target.text)
            } label: {
                Label("Select Text", systemImage: "selection.pin.in.out")
            }
        }
    }
}

/// An emoji as the picture a menu's palette draws. A menu tints a symbol,
/// and shows an emoji only as an image that keeps its own colours.
enum MessageEmojiGlyph {
    @MainActor private static var images: [String: UIImage] = [:]

    @MainActor
    static func image(_ emoji: String) -> UIImage {
        if let image = images[emoji] { return image }
        let text = NSAttributedString(string: emoji, attributes: [.font: UIFont.systemFont(ofSize: 21)])
        let size = text.size()
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            text.draw(at: .zero)
        }.withRenderingMode(.alwaysOriginal)
        images[emoji] = image
        return image
    }
}
