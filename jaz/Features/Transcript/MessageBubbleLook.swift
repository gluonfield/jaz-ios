import SwiftUI

/// How a message bubble is drawn and how much of its row it may take.
struct MessageBubbleLook: Equatable {
    var radius: CGFloat
    var inset: CGFloat
    var fill: Color
    /// The share of the row the bubble may take.
    var share: CGFloat = 1
    /// The room always left beside the bubble.
    var gutter: CGFloat = 0
    var maxWidth: CGFloat = .infinity

    /// A thread's prompt, as the frontend `Bubble`: `rounded-card px-3.5
    /// py-2.5`, kept off the far edge.
    static let prompt = MessageBubbleLook(
        radius: JazTheme.radiusCard,
        inset: 14,
        fill: JazTheme.surface2,
        gutter: userMessageLeadingGutter
    )
    /// The person's own message in a bot chat, as the frontend `ChatBubble`:
    /// `max-w-[84%] rounded-[20px] px-4 py-2.5 bg-bubble-sent`.
    static let sent = MessageBubbleLook(radius: 20, inset: 16, fill: JazTheme.bubbleSent, share: 0.84)
    /// Replies can use the transcript width on a phone, with a reading limit on larger screens.
    static let received = MessageBubbleLook(radius: 20, inset: 16, fill: JazTheme.surface, maxWidth: 720)
}

extension View {
    func messageBubble(_ look: MessageBubbleLook) -> some View {
        padding(.horizontal, look.inset)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: look.radius, style: .continuous)
                    .fill(look.fill)
            )
    }
}

/// A message on its side of the row, as wide as its content up to the
/// look's limit, the way a messenger lays a bubble out.
struct MessageRow: Layout {
    var edge: HorizontalEdge
    var look: MessageBubbleLook
    /// Takes the whole limit, for content with no width of its own.
    var fills = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let message = subviews.first else {
            return .zero
        }
        guard let width = proposal.width else {
            return message.sizeThatFits(.unspecified)
        }
        let size = message.sizeThatFits(ProposedViewSize(width: messageWidth(message, in: width), height: nil))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let message = subviews.first else {
            return
        }
        // Wrapped text is narrower than the width offered; it stays on its edge.
        message.place(
            at: CGPoint(x: edge == .leading ? bounds.minX : bounds.maxX, y: bounds.minY),
            anchor: edge == .leading ? .topLeading : .topTrailing,
            proposal: ProposedViewSize(width: messageWidth(message, in: bounds.width), height: bounds.height)
        )
    }

    /// Content that would fill any width offered still has a width it
    /// needs; the message takes that, up to the limit.
    private func messageWidth(_ message: LayoutSubview, in width: CGFloat) -> CGFloat {
        let limit = max(0, min(width * look.share, width - look.gutter, look.maxWidth))
        return fills ? limit : min(limit, ceil(message.sizeThatFits(.unspecified).width))
    }
}
