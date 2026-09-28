import SwiftUI

private let thinkingDisclosureMaxHeight: CGFloat = 288

struct ThinkingDisclosure: View {
    var text: String
    var pending = false
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    @State private var open = false

    private var revealForFind: Bool {
        containsFindQuery(text, highlight: findHighlight)
    }

    private var effectiveOpen: Bool {
        open || revealForFind
    }

    var body: some View {
        let trimmed = text.trimmed
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        open = !effectiveOpen
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(pending ? "Thinking" : "Thought process")
                            .font(JazFont.ui(12))
                            .liveShimmer(active: pending)
                        Image(systemName: "chevron.right")
                            .font(.jazSystem(10, weight: .semibold))
                            .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                    }
                    .foregroundStyle(JazTheme.ink3)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(effectiveOpen ? "Collapse thought process" : "Expand thought process")

                if effectiveOpen {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack(alignment: .top) {
                            Rectangle()
                                .fill(JazTheme.border.opacity(0.75))
                                .frame(width: 0.5)
                                .frame(maxHeight: .infinity)
                            Circle()
                                .fill(JazTheme.bg)
                                .frame(width: 20, height: 20)
                                .overlay {
                                    Image(systemName: "clock")
                                        .font(.jazSystem(10, weight: .medium))
                                        .foregroundStyle(JazTheme.ink3)
                                }
                        }
                        .frame(width: 20)

                        ScrollView(.vertical) {
                            BoundedMarkdownText(
                                text: trimmed,
                                fontSize: 12,
                                findHighlight: findHighlight,
                                onOpenFileReference: onOpenFileReference,
                                onOpenWebURL: onOpenWebURL
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: thinkingDisclosureMaxHeight)
                    }
                    .padding(.leading, 8)
                    .padding(.vertical, 4)
                    .transition(.opacity)
                }
            }
        }
    }
}
