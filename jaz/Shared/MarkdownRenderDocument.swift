import SwiftUI

nonisolated enum TranscriptTextBudget {
    static let inlineBytes = 4_096
    static let documentBytes = 16_384

    static func pieces(_ source: String) -> [String] {
        if source.isEmpty { return [source] }
        return ranges(in: source).map { String(source[$0]) }
    }

    static func ranges<C: Collection>(in characters: C) -> [Range<C.Index>] where C.Element == Character {
        var ranges: [Range<C.Index>] = []
        var start = characters.startIndex
        while start != characters.endIndex {
            guard !Task.isCancelled else { return [] }
            var end = start
            var lineBreak: C.Index?
            var wordBreak: C.Index?
            var bytes = 0
            while end != characters.endIndex, bytes < inlineBytes {
                let character = characters[end]
                bytes += character.utf8.count
                characters.formIndex(after: &end)
                if bytes >= inlineBytes / 2 {
                    if character.isNewline { lineBreak = end }
                    if character.isWhitespace { wordBreak = end }
                }
            }
            if end != characters.endIndex {
                end = lineBreak ?? wordBreak ?? end
            }
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }
}

/// Keep the request beside its result. A reused row displays only the result
/// for its current input, even if a cancelled task races with replacement.
struct PreparedMarkdownContent<Input: Equatable & Sendable, Output: Sendable, Content: View>: View {
    let input: Input
    let prepare: @Sendable (Input) -> Output
    @ViewBuilder var content: (Output?) -> Content

    @State private var result: MarkdownRenderResult<Input, Output>?

    var body: some View {
        content(result?.value(for: input))
            .task(id: input) {
                let job = Task.detached(priority: .userInitiated) {
                    autoreleasepool { prepare(input) }
                }
                let value = await withTaskCancellationHandler {
                    await job.value
                } onCancel: {
                    job.cancel()
                }
                guard !Task.isCancelled else { return }
                result = MarkdownRenderResult(input: input, output: value)
            }
    }
}

nonisolated struct MarkdownRenderResult<Input: Equatable, Output> {
    let input: Input
    let output: Output

    func value(for currentInput: Input) -> Output? {
        input == currentInput ? output : nil
    }
}
