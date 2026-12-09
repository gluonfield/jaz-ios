import SwiftUI
import UIKit

struct MarkdownCodeBlock: View {
    var language: String?
    var code: String
    var findHighlight: TextFindHighlight?

    @State private var readsCode = false
    @State private var copied = false

    var body: some View {
        var cursor = FindPassageCursor(highlight: findHighlight)
        let languageHighlight = cursor.take(languageLabel)
        let codeHighlight = cursor.take(code)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let languageHighlight {
                    SelectableText(text: renderedLanguageLabel(highlight: languageHighlight))
                } else {
                    Text(renderedLanguageLabel(highlight: nil))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    withAnimation(.easeOut(duration: 0.16)) {
                        copied = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        withAnimation(.easeOut(duration: 0.16)) {
                            copied = false
                        }
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(JazFont.ui(11, weight: .medium))
                        .foregroundStyle(copied ? JazTheme.ok : JazTheme.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Code copied" : "Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(JazTheme.surface)

            Divider().overlay(JazTheme.border)

            ScrollView(.horizontal, showsIndicators: false) {
                Group {
                    if let codeHighlight {
                        let excerpt = hasMore ? FindExcerpt.make(in: code, highlight: codeHighlight) : nil
                        if let excerpt {
                            SelectableText(text: excerpt.applying(to: selectableCode(excerpt.text)))
                        } else {
                            SelectableText(text: selectableCode(code, highlight: codeHighlight))
                        }
                    } else {
                        Text(renderedCode(excerpt, highlight: nil))
                            .textSelection(.enabled)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(10)
            }
            if hasMore {
                Button("Read full code", systemImage: "arrow.up.right.square") { readsCode = true }
                    .font(JazFont.ui(14, weight: .semibold))
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .padding(.horizontal, 10)
            }
        }
        .background(JazTheme.bg)
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .sheet(isPresented: $readsCode) {
            MarkdownReaderSheet(title: "Code", source: code, axes: [.horizontal, .vertical]) {
                PreparedMarkdownContent(input: code, prepare: { TranscriptTextBudget.pieces($0) }) { pieces in
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array((pieces ?? []).enumerated()), id: \.offset) { _, piece in
                            Text(renderedCode(piece, highlight: nil))
                                .fixedSize(horizontal: true, vertical: false)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private var excerpt: String {
        let limit = code.prefix(2_048)
        let lines = limit.split(separator: "\n", maxSplits: 12, omittingEmptySubsequences: false)
        let visible = lines.prefix(12).joined(separator: "\n")
        return visible.isEmpty ? " " : visible
    }

    private var hasMore: Bool {
        excerpt.utf8.count < code.utf8.count
    }

    private var languageLabel: String {
        MarkdownFindSource.codeLanguage(language)
    }

    private func renderedLanguageLabel(highlight: TextFindHighlight?) -> AttributedString {
        var attributed = AttributedString(languageLabel)
        attributed.font = JazFont.mono(10, weight: .medium)
        attributed.uiKit.font = UIFont.monospacedSystemFont(ofSize: 10 * JazFont.scale, weight: .medium)
        attributed.foregroundColor = JazTheme.ink3
        TextFindHighlighter.apply(to: &attributed, highlight: highlight)
        return attributed
    }

    private func selectableCode(_ code: String, highlight: TextFindHighlight? = nil) -> AttributedString {
        var text = renderedCode(code, highlight: nil)
        text.uiKit.font = UIFont.monospacedSystemFont(ofSize: 12 * JazFont.scale, weight: .regular)
        TextFindHighlighter.apply(to: &text, highlight: highlight)
        return text
    }

    private func renderedCode(_ piece: String, highlight: TextFindHighlight?) -> AttributedString {
        var attributed = CodeSyntaxHighlighter.attributedText(
            piece,
            language: language,
            fontSize: 12
        )
        TextFindHighlighter.apply(to: &attributed, highlight: highlight)
        return attributed
    }
}
