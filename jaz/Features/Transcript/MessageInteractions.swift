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
    var jump: Request?
    var highlight: Request?

    func beginReply(_ reply: MessageReply) {
        withAnimation(MessageMotion.replyBar) { draft = .init(reply: reply) }
    }

    func reset() {
        draft = nil
        selection = nil
        jump = nil
        highlight = nil
    }
}

struct MessageInteractionContext {
    var state: MessageInteractionState
    var botActions: BotMessageActions?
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

    func body(content: Content) -> some View {
        @Bindable var state = state
        content
            .environment(\.messageInteractions, MessageInteractionContext(state: state, botActions: botActions))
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

/// What the system lifts off the page when a message is pressed and held.
enum MessageLift: Equatable {
    /// The message is a filled bubble, which lifts as it is.
    case bubble(MessageBubbleLook)
    /// The message sits bare on the page, so it lifts on a card of the page's colour.
    case page

    fileprivate var shape: RoundedRectangle {
        let radius: CGFloat = switch self {
        case .bubble: JazTheme.radiusBubble
        case .page: 18
        }
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    /// The card's margin around a bare message, and its colour.
    fileprivate var card: (inset: CGFloat, fill: Color) {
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
/// Pressing and holding it opens the system's context menu: the message
/// lifts over the dimmed chat with its reactions and actions beside it.
private struct MessageInteractionRow<Content: View>: View {
    var target: MessageInteractionTarget
    var quote: MessageReply?
    var lift: MessageLift
    var content: Content

    @Environment(\.messageInteractions) private var context
    @Environment(ToastStore.self) private var toasts: ToastStore?
    /// The system draws the lifted message outside this hierarchy, where
    /// none of the stores and settings its content reads would reach it.
    @Environment(\.self) private var environment
    @State private var size: CGSize = .zero

    /// A long message lifts as its opening, so the menu keeps its room.
    private static var liftHeight: CGFloat { 340 }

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
        // The menu is empty for a message with neither words nor reactions,
        // and the system then opens nothing.
        let canOpen = !target.text.isEmpty || context.botActions?.canReact(to: target) == true
        return content
            .environment(\.inlineMessageSelection, !canOpen)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .contentShape(.contextMenuPreview, lift.shape)
            .contextMenu {
                MessageActionMenu(target: target, context: context) {
                    toasts?.show("Copied message", style: .success)
                }
            } preview: {
                lifted
            }
    }

    /// The message as the system lifts it: the row's own width, and no
    /// taller than leaves the menu its room.
    private var lifted: some View {
        let height = min(size.height, Self.liftHeight)
        return Group {
            if target.text.utf8.count > TranscriptTextBudget.inlineBytes {
                Text(MessageReply.excerpt(target.text))
                    .font(JazFont.ui(16))
                    .foregroundStyle(JazTheme.ink)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                content.frame(height: size.height, alignment: .top)
            }
        }
            .frame(width: size.width, height: height, alignment: .top)
            .mask {
                if size.height > height {
                    LinearGradient(
                        stops: [.init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                        startPoint: .top, endPoint: .bottom
                    )
                } else {
                    Rectangle()
                }
            }
            .padding(lift.card.inset)
            .background(lift.card.fill)
            .contentShape(.contextMenuPreview, lift.shape)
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
