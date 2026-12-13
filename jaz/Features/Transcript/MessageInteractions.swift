import Observation
import SwiftUI
import UIKit

struct MessageInteractionTarget {
    var address = MessageAddress()
    var role: MessageRole
    var text: String

    var reply: MessageReply? {
        let excerpt = MessageReply.excerpt(text)
        guard let anchor = address.replyAnchor, !excerpt.isEmpty else { return nil }
        return MessageReply(id: anchor, role: role, text: excerpt)
    }
}

@Observable
final class MessageInteractionState {
    struct Request: Identifiable, Equatable {
        var id = UUID()
        var anchor: String
    }

    struct Draft: Identifiable, Equatable {
        var id = UUID()
        var reply: MessageReply
    }

    /// A message's words, opened for selecting.
    struct Selection: Identifiable {
        var id = UUID()
        var text: String
    }

    var draft: Draft?
    var selection: Selection?
    /// The message pressed and held, lifted over the chat.
    var lift: LiftedMessage?
    var jump: Request?
    var highlight: Request?

    func beginReply(_ reply: MessageReply) {
        withAnimation(MessageMotion.replyBar) { draft = .init(reply: reply) }
    }

    func reset() {
        draft = nil
        selection = nil
        lift = nil
        jump = nil
        highlight = nil
    }
}

struct MessageInteractionContext {
    var state: MessageInteractionState
    var botActions: BotMessageActions?
}

/// One thing a message's words offer.
struct MessageAction: Identifiable {
    var title: String
    var symbol: String
    var perform: () -> Void

    var id: String { title }

    /// A reply where the chat takes one, then copying and selecting.
    static func list(
        for target: MessageInteractionTarget, in context: MessageInteractionContext, toasts: ToastStore?
    ) -> [MessageAction] {
        guard !target.text.isEmpty else { return [] }
        var actions: [MessageAction] = []
        if let reply = context.botActions?.reply(for: target) {
            actions.append(MessageAction(title: "Reply", symbol: "arrowshape.turn.up.left") {
                context.state.beginReply(reply)
            })
        }
        actions.append(MessageAction(title: "Copy", symbol: "doc.on.doc") {
            UIPasteboard.general.string = target.text
            toasts?.show("Copied message", style: .success)
        })
        actions.append(MessageAction(title: "Select Text", symbol: "selection.pin.in.out") {
            context.state.selection = .init(text: target.text)
        })
        return actions
    }
}

/// A message lifted off the page. Its row and the overlay drawing it share
/// it: the row says where the message sits, the overlay says when its copy
/// stands in for the row's own.
@Observable
final class LiftedMessage: Identifiable {
    let id = UUID()
    let target: MessageInteractionTarget
    let look: MessageLift
    let actions: [MessageAction]
    let preview: AnyView
    /// Where the message was on screen when it was pressed.
    let origin: CGRect
    /// Where the row's message is on screen now, for the copy to return to:
    /// the row moves when the keyboard leaves or a reaction lands under it.
    var home: CGRect
    /// The lifted copy is drawn, so the row hides its own.
    var covering = false

    init(
        target: MessageInteractionTarget, look: MessageLift, actions: [MessageAction], preview: AnyView, origin: CGRect
    ) {
        self.target = target
        self.look = look
        self.actions = actions
        self.preview = preview
        self.origin = origin
        home = origin
    }
}

struct BotMessageActions {
    var threadID: String
    var canReply: Bool
    var canReact: Bool
    var reactionStore: MessageReactionStore
    /// Gives or takes back an emoji on the message with this ID, whose
    /// reactions were last seen as the list given.
    var setReaction: (String, String, MessageReactionAction, [MessageReaction]) -> Void

    func reply(for target: MessageInteractionTarget) -> MessageReply? {
        canReply ? target.reply : nil
    }

    func canReact(to target: MessageInteractionTarget) -> Bool {
        canReact && target.address.reactionID != nil
    }

    func reactions(for target: MessageInteractionTarget) -> [MessageReaction] {
        guard let id = target.address.reactionID else { return [] }
        return reactionStore.reactions(threadID: threadID, messageID: id, snapshot: target.address.reactions)
    }

    func toggle(_ target: MessageInteractionTarget, _ emoji: String) {
        guard canReact, let id = target.address.reactionID else { return }
        let selected = reactions(for: target).contains { $0.emoji == emoji && $0.reactedByMe }
        setReaction(id, emoji, selected ? .remove : .add, target.address.reactions)
    }
}

extension EnvironmentValues {
    @Entry var messageInteractions: MessageInteractionContext?
    @Entry var inlineMessageSelection = true
}

struct MessageInteractionHost: ViewModifier {
    var threadID: String
    var state: MessageInteractionState
    var botChat = false
    var onNavigate: () -> Void

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(SessionStore.self) private var sessions
    @Environment(StreamCoordinator.self) private var streams
    @Environment(ToastStore.self) private var toasts: ToastStore?
    /// What the person chose from a lifted message, done once the overlay
    /// has left: a sheet or the keyboard cannot open under it.
    @State private var chosen: MessageAction?

    func body(content: Content) -> some View {
        @Bindable var state = state
        let botActions = botActions
        content
            .environment(\.messageInteractions, MessageInteractionContext(state: state, botActions: botActions))
            .fullScreenCover(item: $state.lift) {
                chosen?.perform()
                chosen = nil
            } content: { lift in
                MessageLiftOverlay(lift: lift, botActions: botActions) { action in
                    chosen = action
                    withTransaction(\.disablesAnimations, true) { state.lift = nil }
                }
                .presentationBackground(.clear)
            }
            .sensoryFeedback(trigger: state.lift?.id) { _, lifted in
                lifted == nil ? nil : .impact(weight: .medium)
            }
            .sheet(item: $state.selection) { selection in
                MessageSelectionSheet(text: selection.text)
            }
            .onChange(of: threadID) { state.reset() }
            .task(id: sessions.details[threadID] == nil ? nil : state.jump?.id) {
                guard let request = state.jump, sessions.details[threadID] != nil else { return }
                onNavigate()
                let liveEvents = streams.events(for: threadID)
                guard await !sessions.findReplyParent(request.anchor, in: threadID, liveEvents: liveEvents),
                      !Task.isCancelled, state.jump == request else { return }
                state.jump = nil
                toasts?.show("Original message unavailable")
            }
    }

    private var botActions: BotMessageActions? {
        guard botChat else { return nil }
        let canWrite = connection?.canWriteWorkspace == true
        return BotMessageActions(
            threadID: threadID,
            canReply: canWrite && connection?.supportsMessageReplies == true,
            canReact: canWrite && connection?.supportsMessageReactions == true,
            reactionStore: sessions.messageReactions,
            setReaction: setReaction
        )
    }

    private func setReaction(_ id: String, _ emoji: String, _ action: MessageReactionAction, _ snapshot: [MessageReaction]) {
        guard let connection else { return }
        Task {
            do {
                try await sessions.messageReactions.set(
                    threadID: threadID, messageID: id, emoji: emoji, action: action, snapshot: snapshot, connection: connection
                )
            } catch {
                toasts?.show("Couldn’t update reaction", style: .danger, context: error.localizedDescription)
            }
        }
    }
}

/// What lifts off the page when a message is pressed and held.
enum MessageLift {
    /// The message is a filled bubble, which lifts as it is.
    case bubble
    /// The message sits bare on the page, so it lifts on a card of the page's colour.
    case page

    var shape: RoundedRectangle {
        let radius: CGFloat = switch self {
        case .bubble: JazTheme.radiusBubble
        case .page: 18
        }
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    /// The card's margin around a bare message, and its colour.
    var card: (inset: CGFloat, fill: Color) {
        self == .page ? (12, JazTheme.bg) : (0, .clear)
    }
}

extension View {
    func messageInteractions(
        _ target: MessageInteractionTarget, quote: MessageReply? = nil, lift: MessageLift = .page
    ) -> some View {
        MessageInteractionRow(target: target, quote: quote, lift: lift, content: self)
    }
}

/// A message with the quote it answers above it and its reactions below.
/// Pressing and holding it lifts it over the dimmed chat, with its reactions
/// above it and its actions below.
private struct MessageInteractionRow<Content: View>: View {
    var target: MessageInteractionTarget
    var quote: MessageReply?
    var lift: MessageLift
    var content: Content

    @Environment(\.messageInteractions) private var context
    @Environment(ToastStore.self) private var toasts: ToastStore?
    /// The lifted message is drawn outside this hierarchy, where none of
    /// the stores and settings its content reads would reach it.
    @Environment(\.self) private var environment
    @GestureState private var pressing = false
    /// Where the message is on screen, read while it is pressed or lifted.
    @State private var frame: CGRect = .zero
    /// The lift this row raised.
    @State private var raised: UUID?

    var body: some View {
        if let context {
            let trailing = target.role == .user
            VStack(alignment: trailing ? .trailing : .leading, spacing: 4) {
                if context.botActions != nil, let quote {
                    Button {
                        context.state.jump = .init(anchor: quote.id)
                    } label: {
                        MessageQuoteSnippet(reply: quote)
                    }
                    .buttonStyle(.plain)
                    .disabled(quote.id.isEmpty)
                    .accessibilityHint("Jumps to the original message")
                }
                actionable(context: context)
                    .modifier(MessageFocusHighlight(active: target.address.matches(context.state.highlight?.anchor)))
                if let botActions = context.botActions {
                    let reactions = botActions.reactions(for: target)
                    if !reactions.isEmpty {
                        MessageReactionPills(
                            reactions: reactions, canToggle: botActions.canReact(to: target), trailing: trailing
                        ) {
                            botActions.toggle(target, $0)
                        }
                        .transition(.messageReaction(anchor: trailing ? .topTrailing : .topLeading))
                    }
                }
            }
        } else {
            content
        }
    }

    private func actionable(context: MessageInteractionContext) -> some View {
        let actions = MessageAction.list(for: target, in: context, toasts: toasts)
        // A message with neither words nor reactions has nothing to lift for.
        let canLift = !actions.isEmpty || context.botActions?.canReact(to: target) == true
        let lifted = context.state.lift.flatMap { $0.id == raised ? $0 : nil }
        return content
            .environment(\.inlineMessageSelection, !canLift)
            .opacity(lifted?.covering == true ? 0 : 1)
            .scaleEffect(pressing ? MessageMotion.pressedScale : 1)
            .animation(pressing ? MessageMotion.press : MessageMotion.settle, value: pressing)
            .background {
                // The lifted copy rises from the row and returns to wherever the row is by then.
                if pressing || lifted != nil {
                    Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        frame = $0
                        lifted?.home = $0
                    }
                }
            }
            // Beside the transcript's own gestures: a scroll or a tap passes the message by.
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.4)
                    .updating($pressing) { held, pressing, _ in pressing = held }
                    .onEnded { _ in raise(actions, in: context) },
                isEnabled: canLift
            )
            .accessibilityActions {
                ForEach(actions) { action in
                    Button(action.title, action: action.perform)
                }
            }
    }

    private func raise(_ actions: [MessageAction], in context: MessageInteractionContext) {
        guard context.state.lift == nil, !frame.isEmpty else { return }
        let lifted = LiftedMessage(
            target: target, look: lift, actions: actions, preview: AnyView(preview), origin: frame
        )
        raised = lifted.id
        // The overlay brings the message up itself; the cover under it only appears.
        withTransaction(\.disablesAnimations, true) { context.state.lift = lifted }
    }

    /// The message as it is drawn lifted. A long one lifts as its opening.
    private var preview: some View {
        Group {
            if target.text.utf8.count > TranscriptTextBudget.inlineBytes {
                Text(MessageReply.excerpt(target.text))
                    .font(JazFont.ui(16))
                    .foregroundStyle(JazTheme.ink)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                content
            }
        }
        .environment(\.self, environment)
        .environment(\.messageInteractions, nil)
        .environment(\.inlineMessageSelection, false)
    }
}

struct MessageQuoteSnippet: View {
    var reply: MessageReply

    var body: some View {
        let excerpt = MentionCodec.plainText(reply.text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        Label {
            Text(excerpt)
                .lineLimit(1)
        } icon: {
            Image(systemName: "arrowshape.turn.up.left")
        }
        .font(.footnote)
        .foregroundStyle(JazTheme.ink2)
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .background(JazTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("In reply to \(excerpt)")
    }
}

private struct MessageReactionPills: View {
    var reactions: [MessageReaction]
    var canToggle: Bool
    var trailing: Bool
    var toggle: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 4, horizontalAlignment: trailing ? .trailing : .leading) {
            ForEach(reactions, id: \.emoji) { reaction in
                Button {
                    toggle(reaction.emoji)
                } label: {
                    HStack(spacing: 3) {
                        Text(reaction.emoji)
                            .modifier(ReactionPop(given: reaction.reactedByMe))
                        if reaction.count > 1 {
                            Text(reaction.count, format: .number)
                                .monospacedDigit()
                                .contentTransition(.numericText(value: Double(reaction.count)))
                                .transition(.opacity.combined(with: .scale(scale: 0.6)))
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(JazTheme.ink)
                    .padding(.horizontal, 7)
                    .frame(minHeight: 24)
                    .background(reaction.reactedByMe ? JazTheme.primarySoft : JazTheme.surface2, in: Capsule())
                    .frame(minWidth: 40, minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(!canToggle)
                .accessibilityLabel("\(reaction.emoji), \(reaction.count) reactions")
                .accessibilityAddTraits(reaction.reactedByMe ? .isSelected : [])
                .transition(.messageReaction(anchor: .center))
            }
        }
    }
}

/// The emoji jumps when the person gives it, as a tapback lands.
private struct ReactionPop: ViewModifier {
    var given: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: given) { emoji, scale in
            emoji.scaleEffect(MessageMotion.reduced ? 1 : scale)
        } keyframes: { _ in
            SpringKeyframe(given ? 1.35 : 0.85, duration: 0.14, spring: .snappy)
            SpringKeyframe(1, duration: 0.36, spring: .bouncy)
        }
    }
}

extension MessageInteractionState {
    func finishJump(_ request: Request) {
        highlight = request
        jump = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            if self?.highlight == request { self?.highlight = nil }
        }
    }
}
