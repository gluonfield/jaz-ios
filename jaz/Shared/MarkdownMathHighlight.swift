import SwiftUI

func markdownMathHighlightColor(expression: String, findHighlight: TextFindHighlight?) -> Color? {
    guard TextFindHighlighter.contains(in: expression, highlight: findHighlight) else { return nil }
    return findHighlight?.active == true
        ? JazTheme.accent.opacity(0.52)
        : JazTheme.accentSoft.opacity(0.78)
}
