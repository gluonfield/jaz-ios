import SwiftUI

func markdownMathHighlightColor(expression: String, findHighlight: TextFindHighlight?) -> Color? {
    TextFindHighlighter.backgroundColor(in: expression, highlight: findHighlight)
}
