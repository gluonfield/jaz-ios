import SwiftUI

private final class FilePreviewLineCacheEntry {
    let lines: [String]

    init(lines: [String]) {
        self.lines = lines
    }
}

private final class FilePreviewLineCacheKey: NSObject {
    let content: String
    private let storedHash: Int

    init(content: String) {
        self.content = content
        var hasher = Hasher()
        hasher.combine(content)
        storedHash = hasher.finalize()
    }

    override var hash: Int { storedHash }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? FilePreviewLineCacheKey else { return false }
        return content == other.content
    }
}

private enum FilePreviewLineCache {
    private static let cache: NSCache<FilePreviewLineCacheKey, FilePreviewLineCacheEntry> = {
        let cache = NSCache<FilePreviewLineCacheKey, FilePreviewLineCacheEntry>()
        cache.countLimit = 120
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func lines(for content: String) -> [String] {
        let key = FilePreviewLineCacheKey(content: content)
        if let cached = cache.object(forKey: key) {
            return cached.lines
        }
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        cache.setObject(
            FilePreviewLineCacheEntry(lines: lines),
            forKey: key,
            cost: max(1, content.utf16.count * 2 + lines.count * 24)
        )
        return lines
    }
}

struct SourceFileView: View {
    var file: SessionFileRead
    var highlightLine: Int?

    private var lines: [String] {
        FilePreviewLineCache.lines(for: file.content ?? "")
    }

    private var syntaxPath: String {
        file.relativePath ?? file.path
    }

    private var highlightedLineNumber: Int? {
        guard let highlightLine,
              (1...max(lines.count, 1)).contains(highlightLine)
        else { return nil }
        return highlightLine
    }

    private var scrollTargetKey: String {
        "\(file.path):\(highlightLine ?? 0):\(file.size):\(file.truncated == true)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(file.relativePath ?? file.path)
                    .font(JazFont.mono(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file) + (file.truncated == true ? " truncated" : ""))
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink3)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(JazTheme.surface)

            Divider().overlay(JazTheme.border)

            if file.binary == true {
                ContentUnavailableView(
                    "Binary file",
                    systemImage: "doc.zipper",
                    description: Text("This file cannot be previewed as text.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    GeometryReader { geometry in
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(lines.indices, id: \.self) { index in
                                    let line = lines[index]
                                    let lineNumber = index + 1
                                    HStack(alignment: .top, spacing: 10) {
                                        Text("\(lineNumber)")
                                            .font(JazFont.mono(11))
                                            .foregroundStyle(highlightLine == lineNumber ? JazTheme.primary : JazTheme.ink3)
                                            .frame(width: 42, alignment: .trailing)
                                            .textSelection(.disabled)
                                        Text(renderedLine(line))
                                            .fixedSize(horizontal: true, vertical: true)
                                            .textSelection(.enabled)
                                    }
                                    .padding(.vertical, 2)
                                    .padding(.trailing, 18)
                                    .background(highlightLine == lineNumber ? JazTheme.primarySoft : Color.clear)
                                    .id(lineNumber)
                                }
                            }
                            .padding(.vertical, 10)
                            .frame(minWidth: geometry.size.width, minHeight: geometry.size.height, alignment: .topLeading)
                        }
                        .background(JazTheme.bg)
                        .onAppear {
                            scrollToHighlightedLine(proxy, animated: false)
                        }
                        .onChange(of: scrollTargetKey) { _, _ in
                            scrollToHighlightedLine(proxy, animated: true)
                        }
                    }
                }
            }
        }
    }

    private func scrollToHighlightedLine(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let highlightedLineNumber else { return }
        let action = {
            proxy.scrollTo(highlightedLineNumber, anchor: .center)
        }
        if animated {
            withAnimation(.easeOut(duration: 0.18), action)
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    private func renderedLine(_ line: String) -> AttributedString {
        CodeSyntaxHighlighter.attributedLine(
            line.isEmpty ? " " : line,
            path: syntaxPath,
            fontSize: 12
        )
    }
}

