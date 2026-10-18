import UIKit

/// Lays a hosted view out until a condition has held for 100 ms of passes.
@MainActor
func layoutSettles(
    _ view: UIView,
    within timeout: Duration = .seconds(3),
    until condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var matchedSince: ContinuousClock.Instant?
    while ContinuousClock.now < deadline {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if condition() {
            let since = matchedSince ?? .now
            matchedSince = since
            if since.duration(to: .now) >= .milliseconds(100) {
                return true
            }
        } else {
            matchedSince = nil
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

extension UIView {
    func descendants<ViewType: UIView>(of type: ViewType.Type) -> [ViewType] {
        subviews.flatMap { child in
            ((child as? ViewType).map { [$0] } ?? []) + child.descendants(of: type)
        }
    }
}

extension UIScrollView {
    var bottomOffset: CGFloat {
        max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    var isAtBottom: Bool {
        abs(contentOffset.y - bottomOffset) <= 2
    }

    var geometryDescription: String {
        "offset=\(contentOffset.y), content=\(contentSize.height), viewport=\(bounds.height), insets=\(adjustedContentInset)"
    }
}
