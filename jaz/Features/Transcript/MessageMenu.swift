import SwiftUI
import UIKit

/// Give the native menu a bounded source for the return animation without
/// changing the space the message takes up in the transcript.
struct MessageMenu<Content: View, Menu: View>: View {
    let content: Content
    @ViewBuilder var menu: () -> Menu

    @State private var slice = Slice()
    @Environment(\.self) private var environment

    var body: some View {
        message(removing: slice.outside)
            // iOS uses this shape for the whole animation. It must describe
            // the bounded source here, never the full height of a tall bubble.
            .contentShape([.interaction, .contextMenuPreview], Rectangle())
            .contextMenu(menuItems: menu) {
                // iOS hosts the preview separately. Restore the same stores,
                // typography and line wrapping the reader sees in the chat.
                message(removing: slice.preview)
                    .environment(\.self, environment)
                    .frame(width: slice.width)
                    .clipped()
            }
            .padding(slice.outside)
            .onGeometryChange(for: Slice.self, of: Slice.init) { slice = $0 }
    }

    private func message(removing insets: EdgeInsets) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, -insets.top)
            .padding(.bottom, -insets.bottom)
    }

    private nonisolated struct Slice: Equatable {
        var width: CGFloat?
        var outside = EdgeInsets()
        var preview = EdgeInsets()

        init() {}

        init(_ geometry: GeometryProxy) {
            let size = geometry.size
            width = size.width
            guard let viewport = geometry.bounds(of: .scrollView(axis: .vertical)), viewport.height > 0 else { return }
            // Leave one third of the viewport for actions. Short rows only need their width.
            let previewHeight = viewport.height * 2 / 3
            guard size.height > previewHeight else { return }
            let visible = CGRect(origin: .zero, size: size).intersection(viewport)
            guard !visible.isEmpty else { return }

            // A pan can move the highlighted source before iOS cancels the hold.
            // Keep a half-screen beyond each edge for that motion. Only the
            // preview is clipped to the central part of the visible message.
            outside = insets(around: visible.insetBy(dx: 0, dy: -viewport.height / 2), height: size.height)
            let trim = max(0, visible.height - previewHeight) / 2
            preview = insets(around: visible.insetBy(dx: 0, dy: trim), height: size.height)
        }

        // Whole points prevent fractional layout changes from feeding back into measurement.
        private func insets(around region: CGRect, height: CGFloat) -> EdgeInsets {
            EdgeInsets(
                top: floor(max(0, region.minY)), leading: 0,
                bottom: floor(max(0, height - region.maxY)), trailing: 0
            )
        }
    }
}

/// When a message was sent, as its menu says it: the time today, the date as
/// well before then, and the year once it is another one.
enum MessageSentTime {
    static func string(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        var style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
            .hour()
            .minute()
        if !calendar.isDate(date, inSameDayAs: now) {
            style = style.month(.abbreviated).day()
        }
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) {
            style = style.year()
        }
        return date.formatted(style)
    }
}

/// The bot chat's quick reactions in the native message menu.
struct MessageReactionPalette: View {
    let target: MessageInteractionTarget
    let botActions: BotMessageActions

    private static let quickReactions = ["❤️", "👍", "👎", "😂", "‼️", "✅"].map {
        (emoji: $0, image: UIImage.emoji($0))
    }

    var body: some View {
        let given = botActions.reactions(for: target).filter(\.reactedByMe).map(\.emoji)
        ControlGroup {
            ForEach(Self.quickReactions, id: \.emoji) { emoji, image in
                // A toggle, so the palette marks the emoji already given.
                Toggle(isOn: Binding(get: { given.contains(emoji) }, set: { _ in botActions.toggle(target, emoji) })) {
                    Label {
                        Text(emoji)
                    } icon: {
                        Image(uiImage: image)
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
