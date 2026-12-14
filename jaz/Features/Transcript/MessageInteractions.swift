import Observation
import SwiftUI
import UIKit

struct MessageInteractionTarget {
    var address = MessageAddress()
    var role: MessageRole
    var text: String
    /// When the message was sent, as its chat writes times. Its menu shows it.
    var sentTime: String?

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

extension View {
    func messageInteractions(
        _ target: MessageInteractionTarget, quote: MessageReply? = nil
    ) -> some View {
        MessageInteractionRow(target: target, quote: quote, content: self)
    }
}

/// A message with the quote it answers above it and its reactions below.
private struct MessageInteractionRow<Content: View>: View {
    var target: MessageInteractionTarget
    var quote: MessageReply?
    var content: Content

    @Environment(\.messageInteractions) private var context
    @Environment(ToastStore.self) private var toasts: ToastStore?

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

    @ViewBuilder
    private func actionable(context: MessageInteractionContext) -> some View {
        let reactionActions = context.botActions.flatMap { $0.canReact(to: target) ? $0 : nil }
        if target.text.isEmpty && reactionActions == nil {
            content
        } else {
            let actions = textActions(in: context)
            MessageMenu(content: content) {
                if let reactionActions {
                    MessageReactionPalette(target: target, botActions: reactionActions)
                }
                if target.text.isEmpty {
                    // iOS draws a heading only above actions, so without any the time is a row.
                    if let sentTime = target.sentTime {
                        Text(sentTime)
                    }
                } else {
                    Section {
                        actions
                    } header: {
                        if let sentTime = target.sentTime {
                            Text(sentTime)
                        }
                    }
                }
            }
            .environment(\.inlineMessageSelection, false)
            .accessibilityActions { actions }
        }
    }

    /// The same buttons serve the context menu and VoiceOver.
    @ViewBuilder
    private func textActions(in context: MessageInteractionContext) -> some View {
        if !target.text.isEmpty {
            if context.botActions?.canReply == true, let reply = target.reply {
                Button("Reply", systemImage: "arrowshape.turn.up.left") {
                    context.state.beginReply(reply)
                }
            }
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = target.text
                toasts?.show("Copied message", style: .success)
            }
            Button("Select Text", systemImage: "selection.pin.in.out") {
                context.state.selection = .init(text: target.text)
            }
        }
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
        let reduced = MessageMotion.reduced
        content.keyframeAnimator(initialValue: 1.0, trigger: given) { emoji, scale in
            emoji.scaleEffect(reduced ? 1 : scale)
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
