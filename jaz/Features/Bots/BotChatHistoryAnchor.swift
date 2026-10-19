import SwiftUI
import UIKit

/// Keeps a visible row's lower edge fixed while measured rows are prepended.
/// UIKit coordinates include the actual navigation and keyboard insets.
@MainActor
final class BotChatHistoryAnchor {
    private let rows = NSHashTable<UIView>.weakObjects()

    func register(_ view: UIView) {
        rows.add(view)
    }

    func capture() -> (() -> Void)? {
        let candidates = rows.allObjects.compactMap { view -> (UIView, UIScrollView, CGRect)? in
            var parent = view.superview
            while let current = parent {
                if let scroll = current as? UIScrollView {
                    let frame = view.convert(view.bounds, to: scroll)
                    let visible = scroll.bounds.inset(by: scroll.adjustedContentInset)
                    return frame.intersects(visible) ? (view, scroll, frame) : nil
                }
                parent = current.superview
            }
            return nil
        }
        guard let (view, scroll, frame) = candidates.max(by: { $0.2.minY < $1.2.minY }) else { return nil }
        let bottom = frame.maxY - scroll.contentOffset.y
        return { [weak view, weak scroll] in
            guard let view, let scroll, view.window != nil else { return }
            scroll.window?.layoutIfNeeded()
            let newBottom = view.convert(view.bounds, to: scroll).maxY
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: newBottom - bottom), animated: false)
        }
    }
}

struct BotChatHistoryMarker: UIViewRepresentable {
    let anchor: BotChatHistoryAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.register(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
