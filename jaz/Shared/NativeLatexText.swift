import SwiftUI
import UIKit
import iosMath

enum NativeLatexTextMode {
    case display
    case inline
}

struct NativeLatexText: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    var latex: String
    var fontSize: CGFloat
    var mode: NativeLatexTextMode = .display
    var textColor: Color

    func makeUIView(context: Context) -> LatexLabel {
        let label = LatexLabel()
        label.backgroundColor = .clear
        label.displayErrorInline = true
        label.isOpaque = false
        label.isUserInteractionEnabled = false
        label.isAccessibilityElement = true
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: LatexLabel, context: Context) {
        _ = colorScheme
        label.fontSize = fontSize
        label.mode = mode == .display ? .display : .text
        label.textAlignment = .left
        label.textColor = UIColor(textColor)
        label.setExpression(latex)
        label.backgroundColor = .clear
        label.accessibilityLabel = latex
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LatexLabel, context: Context) -> CGSize? {
        let intrinsic = uiView.sizeThatFits(.zero)
        let minimumHeight = mode == .display ? fontSize * 1.35 : fontSize * 1.1
        let height = max(ceil(intrinsic.height), ceil(minimumHeight))
        return CGSize(width: ceil(intrinsic.width), height: height)
    }
}

final class LatexLabel: MTMathUILabel {
    func setExpression(_ source: String) {
        contentInsets = .zero
        latex = source
        guard error != nil, source.contains(#"\boxed"#) else { return }

        // Let iosMath parse the argument, including nested groups, as a colorless box.
        latex = source.replacing(#/\\boxed(?=\s*\{)/#, with: #"\colorbox{}"#)
        guard let list = mathList else { return }
        let atoms = list.atoms.flatMap { BoxedResult.expand($0) }
        guard atoms.contains(where: { $0 is BoxedResult }) else { return }
        mathList = MTMathList(atomsArray: atoms)
        // iosMath excludes trailing math spaces from its measured width.
        let padding = fontSize / 3
        contentInsets = UIEdgeInsets(top: padding, left: 0, bottom: padding, right: atoms.last is MTMathSpace ? padding : 0)
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard let line = displayList, let atoms = mathList?.atoms else { return }
        for case let group as MTInnerDisplay in line.subDisplays {
            let index = group.range.location
            guard atoms.indices.contains(index), atoms[index] is BoxedResult else { continue }
            let bounds = group.displayBounds().offsetBy(dx: line.position.x, dy: line.position.y)
            let path = UIBezierPath(rect: bounds.insetBy(dx: -fontSize / 4, dy: -fontSize / 4))
            textColor.setStroke()
            path.lineWidth = fontSize * 0.04
            path.stroke()
        }
    }
}

private final class BoxedResult: MTInner {
    static func expand(_ atom: MTMathAtom) -> [MTMathAtom] {
        guard let box = atom as? MTMathColorbox, box.colorString == "" else { return [atom] }
        let result = BoxedResult()
        result.leftBoundary = MTMathAtomFactory.boundaryAtom(forDelimiter: ".")
        result.innerList = box.innerList
        return [MTMathSpace(space: 6), result, MTMathSpace(space: 6)]
    }
}
