import SwiftUI
import UIKit

enum MessageAction {
    case reply
    case copy
    case selectText
    case reaction(String)
    case moreReactions
}

struct MessageActionOverlay: View {
    var lift: MessageInteractionState.Lift
    var reactions: [MessageReaction]?
    var canReply: Bool
    var dismiss: () -> Void
    var action: (MessageAction) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var actionsFocused: Bool
    @State private var lifted = false

    private static let rowHeight: CGFloat = 46
    private static let quickReactions = ["❤️", "👍", "👎", "‼️", "😂", "✅"]

    var body: some View {
        GeometryReader { geometry in
            let margin: CGFloat = 14
            let width = max(0, geometry.size.width - 2 * margin)
            let hasText = !lift.target.text.isEmpty
            let menuHeight = hasText ? Self.rowHeight * (canReply ? 3 : 2) : 0
            let barHeight: CGFloat = reactions == nil ? 0 : 50
            let spacing: CGFloat = 8
            let chromeHeight = barHeight + menuHeight + (barHeight > 0 ? spacing : 0) + (menuHeight > 0 ? spacing : 0)
            let previewHeight = min(lift.frame.height, max(1, geometry.size.height - chromeHeight - 2 * margin))
            let previewWidth = min(lift.frame.width, width)
            let barWidth = min(326, width)
            let menuWidth = min(210, width)
            let stackWidth = max(previewWidth, reactions == nil ? 0 : barWidth, hasText ? menuWidth : 0)
            let stackHeight = previewHeight + chromeHeight
            let origin = geometry.frame(in: .global).origin
            let sourceX = lift.target.role == .user ? lift.frame.maxX - stackWidth : lift.frame.minX
            let x = min(max(margin, sourceX - origin.x), max(margin, geometry.size.width - margin - stackWidth))
            let sourceY = lift.frame.minY - origin.y - (barHeight > 0 ? barHeight + spacing : 0)
            let y = min(max(margin, sourceY), max(margin, geometry.size.height - margin - stackHeight))
            let trailing = lift.target.role == .user

            scrim
            VStack(alignment: trailing ? .trailing : .leading, spacing: spacing) {
                if let reactions {
                    reactionBar(reactions)
                        .frame(width: barWidth, height: barHeight)
                        .background(JazTheme.surface, in: Capsule())
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 5)
                }
                lift.preview
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: previewWidth, height: previewHeight, alignment: .top)
                    .background(JazTheme.bg, in: RoundedRectangle(cornerRadius: JazTheme.radiusCard))
                    .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard))
                    .shadow(color: .black.opacity(0.21), radius: 18, y: 7)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                if hasText {
                    menu
                        .frame(width: menuWidth)
                        .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 5)
                }
            }
            .frame(width: stackWidth, alignment: trailing ? .trailing : .leading)
            .scaleEffect(lifted ? 1 : 0.96, anchor: trailing ? .trailing : .leading)
            .position(x: x + stackWidth / 2, y: y + stackHeight / 2)
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.88)) { lifted = true }
            actionsFocused = true
        }
        .accessibilityAction(.escape, dismiss)
    }

    private var scrim: some View {
        Rectangle()
            .fill(.regularMaterial)
            .overlay(.black.opacity(0.22))
            .ignoresSafeArea()
            .onTapGesture(perform: dismiss)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Dismiss message actions")
            .accessibilityAction(.default, dismiss)
    }

    private func reactionBar(_ reactions: [MessageReaction]) -> some View {
        HStack(spacing: 0) {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                let selected = reactions.contains { $0.emoji == emoji && $0.reactedByMe }
                Button {
                    action(.reaction(emoji))
                } label: {
                    Text(emoji)
                        .font(.system(size: 25))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(selected ? JazTheme.primarySoft : .clear, in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Button {
                action(.moreReactions)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(JazTheme.ink2)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More reactions")
            .accessibilityFocused($actionsFocused, equals: lift.target.text.isEmpty)
        }
        .padding(.horizontal, 4)
    }

    private var menu: some View {
        VStack(spacing: 0) {
            if canReply {
                row("Reply", icon: "arrowshape.turn.up.left", action: .reply)
            }
            row("Copy", icon: "doc.on.doc", action: .copy)
            row("Select Text", icon: "selection.pin.in.out", action: .selectText)
        }
        .accessibilityFocused($actionsFocused)
    }

    private func row(_ label: String, icon: String, action item: MessageAction) -> some View {
        Button {
            action(item)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 21)
                Text(label)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.body)
        .foregroundStyle(JazTheme.ink)
    }
}
