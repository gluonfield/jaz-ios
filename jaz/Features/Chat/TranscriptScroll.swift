import SwiftUI

private let transcriptNearBottomThreshold: CGFloat = 80

/// Owns the one sticky choice behind transcript size-change anchoring.
/// Content updates never resume following after the user has taken control.
struct TranscriptScrollPolicy {
    private(set) var isFollowing = true

    var sizeChangeAnchor: UnitPoint? {
        isFollowing ? .bottom : nil
    }

    mutating func reset() {
        self = TranscriptScrollPolicy()
    }

    mutating func resumeFollowing() {
        isFollowing = true
    }

    mutating func stopFollowing() {
        isFollowing = false
    }
}

/// The sole SwiftUI owner of transcript scrolling mechanics. The parent owns
/// intent (follow latest versus browse history); this view maps that intent to
/// native initial- and size-change anchors and reports user interaction.
struct TranscriptScrollContainer<Content: View>: View {
    @Binding private var position: ScrollPosition
    @Binding private var isNearBottom: Bool

    private let sizeChangeAnchor: UnitPoint?
    private let onUserInteraction: () -> Void
    private let onTap: () -> Void
    private let content: Content

    init(
        position: Binding<ScrollPosition>,
        isNearBottom: Binding<Bool>,
        sizeChangeAnchor: UnitPoint?,
        onUserInteraction: @escaping () -> Void,
        onTap: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        _position = position
        _isNearBottom = isNearBottom
        self.sizeChangeAnchor = sizeChangeAnchor
        self.onUserInteraction = onUserInteraction
        self.onTap = onTap
        self.content = content()
    }

    var body: some View {
        ScrollView {
            content
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(sizeChangeAnchor, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                onTap()
            }
        )
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= max(
                0,
                geometry.contentSize.height - transcriptNearBottomThreshold
            )
        } action: { _, nextIsNearBottom in
            isNearBottom = nextIsNearBottom
        }
        .onScrollPhaseChange { _, phase in
            // `.tracking` also covers a simple tap. Yield only after content
            // actually begins moving under the user's gesture.
            if phase == .interacting {
                onUserInteraction()
            }
        }
        // ChatView reserves the composer below the viewport. Keep the newest
        // message fully visible at the bottom, including when the keyboard opens.
        .jazScrollEdgeFade(top: 104)
    }
}
