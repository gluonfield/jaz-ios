import SwiftUI

/// Where a lifted message, the reactions above it and the actions below it
/// sit on screen. The message stays where its row drew it when all three fit
/// there, and otherwise moves by as little as fits them. One too tall for
/// the room between the bar and the menu fills that room and is cut there.
struct MessageLiftLayout {
    /// The room kept clear inside the screen's safe area.
    static let margin: CGFloat = 12
    /// The room between the message and what floats beside it.
    static let gap: CGFloat = 10

    /// The frame the message is drawn in.
    var message: CGRect
    /// Where the whole message lies. One too tall for its room runs on,
    /// unseen, above and below the frame it is drawn in.
    var whole: CGRect
    var bar: CGRect?
    var menu: CGRect?

    /// The message is too tall for its room, which shows a part of it.
    var cuts: Bool { message.height < whole.height }

    /// `home` is the message as its row drew it and `area` the screen's safe
    /// area, both in one coordinate space. A sent message keeps its bar and
    /// menu on its trailing edge.
    init(home: CGRect, trailing: Bool, area: CGRect, bar barSize: CGSize?, menu menuSize: CGSize?) {
        let above = barSize.map { $0.height + Self.gap } ?? 0
        let below = menuSize.map { $0.height + Self.gap } ?? 0
        let top = area.minY + Self.margin + above
        let bottom = area.maxY - Self.margin - below
        let height = min(home.height, max(0, bottom - top))
        let y = min(max(home.minY, top), bottom - height)
        // A message too tall for its room keeps on screen what was there,
        // and moves only as far as fills the room.
        let start = min(max(home.minY, y + height - home.height), y)
        func beside(_ size: CGSize, y: CGFloat) -> CGRect {
            let width = min(size.width, area.width - 2 * Self.margin)
            let x = trailing ? home.maxX - width : home.minX
            let fitted = min(max(x, area.minX + Self.margin), area.maxX - Self.margin - width)
            return CGRect(x: fitted, y: y, width: width, height: size.height)
        }
        message = CGRect(x: home.minX, y: y, width: home.width, height: height)
        whole = CGRect(x: home.minX, y: start, width: home.width, height: home.height)
        bar = barSize.map { beside($0, y: y - above) }
        menu = menuSize.map { beside($0, y: y + height + Self.gap) }
    }
}

/// A pressed message lifted over the dimmed chat: its quick reactions float
/// in a bar above it and its actions in a menu below. A tap anywhere else
/// puts it back.
struct MessageLiftOverlay: View {
    var lift: LiftedMessage
    var botActions: BotMessageActions?
    /// Takes the overlay away, with what the person chose from the menu.
    var finish: (MessageAction?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var phase = Phase.sunk
    @State private var picks = 0
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var menuWidth: CGFloat = 250

    /// Where the copy is on its way: sunk into its row as the finger pressed
    /// it, open over the chat, then settling back into the row at rest.
    private enum Phase {
        case sunk
        case open
        case settling
    }

    private var open: Bool { phase == .open }
    private var trailing: Bool { lift.target.role == .user }

    var body: some View {
        // The reader keeps to the safe area, so the bar and the menu laid out
        // in it stay clear of the camera housing and the home indicator.
        GeometryReader { proxy in
            // The message rests where it was pressed, so nothing moves under a finger aiming at it.
            let rest = layout(around: card(around: lift.origin, in: proxy), in: proxy)
            // It travels from its row and back; Reduce Motion keeps it where it rests.
            let home = card(around: lift.home, in: proxy)
            let lifted = open || MessageMotion.reduced
            let whole = lifted ? rest.whole : home
            // A message cut to its room is only ever drawn inside it: over
            // the chat's bars it would be drawn where its row is not.
            let message = lifted || rest.cuts ? rest.message : home
            ZStack(alignment: .topLeading) {
                scrim
                if let bar = rest.bar {
                    reactionBar
                        .modifier(Floating(open: open, anchor: trailing ? .bottomTrailing : .bottomLeading))
                        .placed(in: bar)
                }
                copy(of: whole, showing: message)
                    .placed(in: message)
                if let menu = rest.menu {
                    MessageActionMenu(actions: lift.actions, rowHeight: rowHeight) { close(choosing: $0) }
                        .modifier(Floating(open: open, anchor: trailing ? .topTrailing : .topLeading))
                        .placed(in: menu)
                }
            }
            // A row that moves while its message settles back is followed there.
            .animation(MessageMotion.settle, value: lift.home)
            .onAppear {
                // The row of a message cut to its room goes on showing the rest of it.
                lift.covering = !rest.cuts
                withAnimation(MessageMotion.lift) { phase = .open }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: picks)
        .accessibilityAction(.escape) { close() }
    }

    /// A frame the message's row reported on screen, as the card around the
    /// message in this view's own space.
    private func card(around frame: CGRect, in proxy: GeometryProxy) -> CGRect {
        let origin = proxy.frame(in: .global).origin
        let inset = lift.look.card.inset
        return frame.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -inset, dy: -inset)
    }

    private func layout(around message: CGRect, in proxy: GeometryProxy) -> MessageLiftLayout {
        let canReact = botActions?.canReact(to: lift.target) == true
        return MessageLiftLayout(
            home: message,
            trailing: trailing,
            area: CGRect(origin: .zero, size: proxy.size),
            bar: canReact ? MessageReactionBar.size : nil,
            menu: lift.actions.isEmpty ? nil : MessageActionMenu.size(
                rows: lift.actions.count, rowHeight: rowHeight, width: menuWidth
            )
        )
    }

    private var reactionBar: some View {
        MessageReactionBar(
            given: botActions?.reactions(for: lift.target).filter(\.reactedByMe).map(\.emoji) ?? [],
            open: open
        ) { emoji in
            picks += 1
            botActions?.toggle(lift.target, emoji)
            close()
        }
    }

    /// The message's copy on its card, lying in `whole` and drawn only
    /// inside `frame`. Where it runs on past the frame it fades out.
    private func copy(of whole: CGRect, showing frame: CGRect) -> some View {
        let card = lift.look.card
        let fade: CGFloat = 44
        return lift.preview
            .frame(width: lift.origin.width, height: lift.origin.height, alignment: .top)
            .padding(card.inset)
            .background(card.fill)
            .clipShape(lift.look.shape)
            // Sunk about its middle, as its row is under the finger, and only
            // before it rises: it settles back at the size of its row at rest.
            .scaleEffect(phase == .sunk ? MessageMotion.pressedScale : 1)
            .offset(y: whole.minY - frame.minY)
            .frame(height: frame.height, alignment: .top)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: whole.minY < frame.minY ? fade : 0)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: whole.maxY > frame.maxY ? fade : 0)
                }
            }
            .shadow(color: .black.opacity(open ? 0.2 : 0), radius: 22, y: 10)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The chat stays sharp behind the lifted message, only dimmer, out to
    /// the screen's edges.
    private var scrim: some View {
        Color.black
            .opacity(colorScheme == .dark ? 0.6 : 0.3)
            .opacity(open ? 1 : 0)
            .contentShape(Rectangle())
            .onTapGesture { close() }
            .accessibilityElement()
            .accessibilityLabel("Dismiss")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { close() }
            .accessibilitySortPriority(-1)
            .ignoresSafeArea()
    }

    /// Settles the message back into its row, then leaves.
    private func close(choosing action: MessageAction? = nil) {
        guard open else { return }
        withAnimation(MessageMotion.settle) {
            phase = .settling
        } completion: {
            finish(action)
        }
    }
}

/// How the bar and the menu arrive beside the message: grown out of the
/// corner nearest it.
private struct Floating: ViewModifier {
    var open: Bool
    var anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .scaleEffect(open || MessageMotion.reduced ? 1 : 0.5, anchor: anchor)
            .opacity(open ? 1 : 0)
    }
}

private extension View {
    /// Draws the view in a frame of the overlay's own space.
    func placed(in frame: CGRect) -> some View {
        self.frame(width: frame.width, height: frame.height, alignment: .top)
            .offset(x: frame.minX, y: frame.minY)
    }
}

private extension Glass {
    /// Glass that carries enough of the app's surface for the bar's and the
    /// menu's contents to read over the chat behind them.
    static var messageLift: Glass { .regular.tint(JazTheme.surface.opacity(0.55)) }
}

/// The quick reactions, one tap each. The ones already given are marked.
private struct MessageReactionBar: View {
    var given: [String]
    var open: Bool
    var pick: (String) -> Void

    private static let reactions = ["❤️", "👍", "👎", "😂", "‼️", "✅"]
    private static let side: CGFloat = 44
    private static let inset: CGFloat = 5

    static var size: CGSize {
        CGSize(width: CGFloat(reactions.count) * side + 2 * inset, height: side + 2 * inset)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(Self.reactions.enumerated()), id: \.element) { index, emoji in
                let selected = given.contains(emoji)
                Button {
                    pick(emoji)
                } label: {
                    Text(emoji)
                        .font(.system(size: 27))
                        .frame(width: Self.side, height: Self.side)
                        .background(JazTheme.ink.opacity(selected ? 0.14 : 0), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PressableButtonStyle(pressedScale: 0.8))
                .accessibilityAddTraits(selected ? .isSelected : [])
                // Each emoji pops in a beat after the one before it.
                .scaleEffect(open || MessageMotion.reduced ? 1 : 0.4)
                .animation(MessageMotion.lift.delay(open ? Double(index) * 0.025 : 0), value: open)
            }
        }
        .padding(Self.inset)
        .glassEffect(.messageLift, in: Capsule())
    }
}

/// The actions on a message's words, as a menu's rows.
private struct MessageActionMenu: View {
    var actions: [MessageAction]
    var rowHeight: CGFloat
    var choose: (MessageAction) -> Void

    private static let inset: CGFloat = 6

    static func size(rows: Int, rowHeight: CGFloat, width: CGFloat) -> CGSize {
        CGSize(width: width, height: CGFloat(rows) * rowHeight + 2 * inset)
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(actions) { action in
                Button {
                    choose(action)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: action.symbol)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        Text(action.title)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.body)
                    .foregroundStyle(JazTheme.ink)
                    .padding(.horizontal, 12)
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MessageActionRowStyle())
            }
        }
        .padding(Self.inset)
        .glassEffect(.messageLift, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

/// A menu row darkens under the finger.
private struct MessageActionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                JazTheme.ink.opacity(configuration.isPressed ? 0.1 : 0),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
    }
}
