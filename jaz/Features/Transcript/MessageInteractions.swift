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

    struct Lift {
        var target: MessageInteractionTarget
        var frame: CGRect
        var preview: AnyView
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
    var lift: Lift?
    var sheet: Sheet?
    var jump: Request?
    var highlight: Request?

    func reset() {
        draft = nil
        lift = nil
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
    var setReaction: (String, String, MessageReactionAction) -> Void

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
        setReaction(id, emoji, selected ? .remove : .add)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .accessibilityHidden(state.lift != nil)
            .overlay {
                if let lift = state.lift {
                    MessageActionOverlay(
                        lift: lift,
                        reactions: context.canReact(to: lift.target) ? context.reactions(for: lift.target) : nil,
                        canReply: context.canReply && lift.target.reply != nil,
                        dismiss: close,
                        action: { perform($0, on: lift.target, context: context) }
                    )
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.lift != nil)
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

    private func close() {
        state.lift = nil
    }

    private func perform(_ action: MessageAction, on target: MessageInteractionTarget, context: MessageInteractionContext) {
        close()
        switch action {
        case .reply:
            if let reply = target.reply { state.draft = .init(reply: reply) }
        case .copy:
            UIPasteboard.general.string = target.text
            toasts?.show("Copied message", style: .success)
        case .selectText:
            state.sheet = .selection(target.text)
        case let .reaction(emoji):
            context.toggle(target, emoji)
        case .moreReactions:
            state.sheet = .emoji(target)
        }
    }

    private func setReaction(_ id: String, _ emoji: String, _ action: MessageReactionAction) {
        guard let connection else { return }
        Task {
            do {
                try await sessions.messageReactions.set(threadID: threadID, messageID: id, emoji: emoji, action: action, connection: connection)
            } catch {
                toasts?.show("Couldn’t update reaction", style: .danger, context: error.localizedDescription)
            }
        }
    }
}

extension View {
    func messageInteractions(_ target: MessageInteractionTarget, quote: MessageReply? = nil) -> some View {
        modifier(MessageInteractionRow(target: target, quote: quote))
    }
}

private struct MessageInteractionRow: ViewModifier {
    var target: MessageInteractionTarget
    var quote: MessageReply?

    @Environment(\.messageInteractions) private var context
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        if let context {
            let alignment: HorizontalAlignment = target.role == .user ? .trailing : .leading
            VStack(alignment: alignment, spacing: 4) {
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
                actionable(content, context: context)
                    .modifier(MessageFocusHighlight(active: target.address.matches(context.state.highlight?.anchor)))
                let reactions = context.reactions(for: target)
                if !reactions.isEmpty {
                    MessageReactionPills(reactions: reactions, canToggle: context.canReact(to: target), alignment: target.role == .user ? .trailing : .leading) {
                        context.toggle(target, $0)
                    }
                }
            }
        } else {
            content
        }
    }

    private func actionable(_ content: Content, context: MessageInteractionContext) -> some View {
        let canOpen = !target.text.isEmpty || context.canReact(to: target)
        return content
            .environment(\.inlineMessageSelection, !canOpen)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.42).onEnded { _ in
                if canOpen { lift(content, context: context) }
            })
            .accessibilityAction(named: Text("Message actions")) {
                if canOpen { lift(content, context: context) }
            }
    }

    private func lift(_ content: Content, context: MessageInteractionContext) {
        guard context.state.lift == nil, !frame.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        context.state.lift = .init(
            target: target,
            frame: frame,
            preview: AnyView(content
                .environment(\.messageInteractions, nil)
                .environment(\.inlineMessageSelection, false)
                .environment(\.transcriptSessionID, context.threadID))
        )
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
    var alignment: FlowLayoutHorizontalAlignment
    var toggle: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 4, horizontalAlignment: alignment) {
            ForEach(reactions, id: \.emoji) { reaction in
                Button {
                    toggle(reaction.emoji)
                } label: {
                    HStack(spacing: 3) {
                        Text(reaction.emoji)
                        if reaction.count > 1 {
                            Text(reaction.count, format: .number).monospacedDigit()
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
                .buttonStyle(.plain)
                .disabled(!canToggle)
                .accessibilityLabel("\(reaction.emoji), \(reaction.count) reactions")
                .accessibilityAddTraits(reaction.reactedByMe ? .isSelected : [])
            }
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
