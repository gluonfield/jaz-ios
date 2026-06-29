import SwiftUI
import UIKit
import iosMath

struct NativeLatexText: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    var latex: String
    var fontSize: CGFloat
    var textColor: Color

    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.backgroundColor = .clear
        label.displayErrorInline = true
        label.isOpaque = false
        label.isUserInteractionEnabled = false
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: MTMathUILabel, context: Context) {
        _ = colorScheme
        label.latex = latex
        label.fontSize = fontSize
        label.mode = .display
        label.textAlignment = .left
        label.textColor = UIColor(textColor)
        label.contentInsets = .zero
        label.backgroundColor = .clear
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MTMathUILabel, context: Context) -> CGSize? {
        let intrinsic = uiView.sizeThatFits(.zero)
        let height = max(ceil(intrinsic.height), ceil(fontSize * 1.35))

        if let width = proposal.width, width.isFinite {
            return CGSize(width: width, height: height)
        }

        return CGSize(width: ceil(intrinsic.width), height: height)
    }
}
