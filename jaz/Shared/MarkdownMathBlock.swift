import SwiftUI

struct MarkdownMathBlock: View {
    var expression: String
    var findHighlight: TextFindHighlight?

    var body: some View {
        ScrollView(.horizontal) {
            NativeLatexText(
                latex: expression,
                fontSize: 18,
                mode: .display,
                textColor: JazTheme.ink
            )
            .padding(.vertical, 3)
            .background {
                if let highlightColor = markdownMathHighlightColor(expression: expression, findHighlight: findHighlight) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(highlightColor)
                }
            }
            .accessibilityLabel(expression)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
