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

    enum Sheet: Identifiable {
        case selection(String)
        case emoji(MessageInteractionTarget)

        var id: String {
            switch self {
            case .selection: "selection"
            case .emoji: "emoji"
            }
        }
    }

    var draft: Draft?
    var sheet: Sheet?
    var jump: Request?
    var highlight: Request?

    func reset() {
        draft = nil
        sheet = nil
        jump = nil
        highlight = nil
    }
}

struct MessageInteractionContext {
    var threadID: String
    var state: MessageInteractionState
    var canReply: Bool
    var canReact: Bool
    var reactionStore: MessageReactionStore
    /// Gives or takes back an emoji on the message with this ID, whose
    /// reactions were last seen as the list given.
    var setReaction: (String, String, MessageReactionAction, [MessageReaction]) -> Void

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

    func reply(to target: MessageInteractionTarget) {
        guard canReply, let reply = target.reply else { return }
        withAnimation(MessageMotion.replyBar) { state.draft = .init(reply: reply) }
    }
}

extension EnvironmentValues {
    @Entry var messageInteractions: MessageInteractionContext?
    @Entry var inlineMessageSelection = true
}

struct MessageInteractionHost: ViewModifier {
    var threadID: String
    var state: MessageInteractionState
    var allowsReplies: Bool
    var onNavigate: () -> Void

    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(SessionStore.self) private var sessions
    @Environment(StreamCoordinator.self) private var streams
    @Environment(ToastStore.self) private var toasts: ToastStore?

    func body(content: Content) -> some View {
        @Bindable var state = state
        let canWrite = connection?.canWriteWorkspace ?? false
        let context = MessageInteractionContext(
            threadID: threadID,
            state: state,
            canReply: allowsReplies && canWrite && connection?.supportsMessageReplies == true,
            canReact: canWrite && connection?.supportsMessageReactions == true,
            reactionStore: sessions.messageReactions,
            setReaction: setReaction
        )
        content
            .environment(\.messageInteractions, context)
            .sheet(item: $state.sheet) { sheet in
                switch sheet {
                case let .selection(text):
                    MessageSelectionSheet(text: text)
                case let .emoji(target):
                    MessageEmojiSheet { context.toggle(target, $0) }
                }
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

    fileprivate var radius: CGFloat {
        switch self {
        case let .bubble(look): look.radius
        case .page: 18
        }
    }

    fileprivate var inset: CGFloat {
        self == .page ? 12 : 0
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
/// lifts over the blurred chat with its reactions and actions beside it.
private struct MessageInteractionRow<Content: View>: View {
    var target: MessageInteractionTarget
    var quote: MessageReply?
    var lift: MessageLift
    var content: Content

    @Environment(\.messageInteractions) private var context
    @Environment(ToastStore.self) private var toasts: ToastStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                if let quote {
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
                let reactions = context.reactions(for: target)
                if !reactions.isEmpty {
                    MessageReactionPills(
                        reactions: reactions, canToggle: context.canReact(to: target), trailing: trailing
                    ) {
                        context.toggle(target, $0)
                    }
                    .transition(.messageReaction(anchor: trailing ? .topTrailing : .topLeading, reduceMotion: reduceMotion))
                }
            }
        } else {
            content
        }
    }

    private func actionable(context: MessageInteractionContext) -> some View {
        let canOpen = !target.text.isEmpty || context.canReact(to: target)
        let shape = RoundedRectangle(cornerRadius: lift.radius, style: .continuous)
        return content
            .environment(\.inlineMessageSelection, !canOpen)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .contentShape(.contextMenuPreview, shape)
            .contextMenu {
                if canOpen {
                    MessageActionMenu(target: target, context: context) {
                        toasts?.show("Copied message", style: .success)
                    }
                }
            } preview: {
                lifted
            }
    }

    /// The message as the system lifts it: the row's own width, and no
    /// taller than leaves the menu its room.
    private var lifted: some View {
        let height = min(size.height, Self.liftHeight)
        return content
            .frame(width: size.width, height: size.height, alignment: .top)
            .frame(height: height, alignment: .top)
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
            .padding(lift.inset)
            .background(lift == .page ? JazTheme.bg : .clear)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: lift.radius, style: .continuous))
            .environment(\.self, environment)
            .environment(\.messageInteractions, nil)
            .environment(\.inlineMessageSelection, false)
    }
}

struct MessageQuoteSnippet: View {
    var reply: MessageReply

    var body: some View {
        Label {
            Text(reply.text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                .lineLimit(1)
        } icon: {
            Image(systemName: "arrowshape.turn.up.left")
        }
        .font(.footnote)
        .foregroundStyle(JazTheme.ink2)
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .background(JazTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("In reply to \(reply.text)")
    }
}

private struct MessageReactionPills: View {
    var reactions: [MessageReaction]
    var canToggle: Bool
    var trailing: Bool
    var toggle: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FlowLayout(spacing: 4, horizontalAlignment: trailing ? .trailing : .leading) {
            ForEach(reactions, id: \.emoji) { reaction in
                Button {
                    toggle(reaction.emoji)
                } label: {
                    HStack(spacing: 3) {
                        Text(reaction.emoji)
                            .modifier(ReactionPop(given: reaction.reactedByMe, reduceMotion: reduceMotion))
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
                .transition(.messageReaction(anchor: .center, reduceMotion: reduceMotion))
            }
        }
    }
}

/// The emoji jumps when the person gives it, as a tapback lands.
private struct ReactionPop: ViewModifier {
    var given: Bool
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: given) { emoji, scale in
            emoji.scaleEffect(reduceMotion ? 1 : scale)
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
