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
    private var boxes = IndexSet()

    func setExpression(_ source: String) {
        boxes.removeAll()
        contentInsets = .zero
        latex = source
        guard error != nil, source.contains(#"\boxed"#) else { return }

        // iosMath parses the argument of a color box, including nested groups,
        // but has no unfilled box. Use its delimiter layout for the outline.
        latex = source.replacing(#/\\boxed(?=\s*\{)/#, with: #"\colorbox{}"#)
        guard let list = mathList else { return }
        var atoms: [MTMathAtom] = []
        for atom in list.atoms {
            guard let box = atom as? MTMathColorbox, box.colorString == "" else {
                atoms.append(atom)
                continue
            }
            let inner = MTInner()
            inner.leftBoundary = MTMathAtomFactory.boundaryAtom(forDelimiter: ".")
            inner.innerList = box.innerList
            atoms.append(MTMathSpace(space: 6))
            boxes.insert(atoms.count)
            atoms.append(inner)
            atoms.append(MTMathSpace(space: 6))
        }
        guard !boxes.isEmpty else { return }
        mathList = MTMathList(atomsArray: atoms)
        let padding = fontSize / 3
        contentInsets = UIEdgeInsets(top: padding, left: 0, bottom: padding, right: padding)
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard !boxes.isEmpty, let line = displayList else { return }
        textColor.setStroke()
        for case let group as MTInnerDisplay in line.subDisplays where boxes.contains(group.range.location) {
            let bounds = group.displayBounds().offsetBy(dx: line.position.x, dy: line.position.y)
            let path = UIBezierPath(rect: bounds.insetBy(dx: -fontSize / 4, dy: -fontSize / 4))
            path.lineWidth = fontSize * 0.04
            path.stroke()
        }
    }
}
