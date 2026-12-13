import UIKit

extension UIView {
    /// The nearest scroll view the view sits in, or the view itself when it is one.
    var enclosingScrollView: UIScrollView? {
        sequence(first: self, next: \.superview)
            .lazy
            .compactMap { $0 as? UIScrollView }
            .first
    }
}
