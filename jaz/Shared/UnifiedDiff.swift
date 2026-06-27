import Foundation

enum UnifiedDiffLineKind: Hashable, Sendable {
    case context
    case add
    case delete
}

struct UnifiedDiffLine: Hashable, Sendable {
    var kind: UnifiedDiffLineKind
    var oldNumber: Int?
    var newNumber: Int?
    var text: String
}

struct UnifiedDiffHunk: Hashable, Sendable {
    var oldStart: Int
    var oldLines: Int
    var newStart: Int
    var newLines: Int
    var context: String
    var lines: [UnifiedDiffLine]
}

private final class UnifiedDiffCacheKey: NSObject {
    let patch: String
    private let storedHash: Int

    init(patch: String) {
        self.patch = patch
        var hasher = Hasher()
        hasher.combine(patch)
        storedHash = hasher.finalize()
    }

    override var hash: Int { storedHash }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? UnifiedDiffCacheKey else { return false }
        return patch == other.patch
    }
}

private final class UnifiedDiffCacheEntry {
    let hunks: [UnifiedDiffHunk]

    init(hunks: [UnifiedDiffHunk]) {
        self.hunks = hunks
    }
}

enum UnifiedDiffParser {
    private static let cache: NSCache<UnifiedDiffCacheKey, UnifiedDiffCacheEntry> = {
        let cache = NSCache<UnifiedDiffCacheKey, UnifiedDiffCacheEntry>()
        cache.countLimit = 300
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private static let hunkHeaderRegex = try! NSRegularExpression(
        pattern: #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@ ?(.*)$"#
    )

    static func parse(_ patch: String) -> [UnifiedDiffHunk] {
        let key = UnifiedDiffCacheKey(patch: patch)
        if let cached = cache.object(forKey: key) {
            return cached.hunks
        }
        let hunks = parseUncached(patch)
        cache.setObject(
            UnifiedDiffCacheEntry(hunks: hunks),
            forKey: key,
            cost: max(1, patch.utf16.count * 2 + hunks.reduce(0) { $0 + $1.lines.count * 64 })
        )
        return hunks
    }

    private static func parseUncached(_ patch: String) -> [UnifiedDiffHunk] {
        var hunks: [UnifiedDiffHunk] = []
        var current: UnifiedDiffHunk?
        var oldNumber = 0
        var newNumber = 0
        var oldRemaining = 0
        var newRemaining = 0

        for line in patch.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if oldRemaining <= 0 && newRemaining <= 0 {
                guard let header = parseHeader(line) else {
                    continue
                }
                if let current {
                    hunks.append(current)
                }
                oldNumber = header.oldStart
                newNumber = header.newStart
                oldRemaining = header.oldLines
                newRemaining = header.newLines
                current = UnifiedDiffHunk(
                    oldStart: header.oldStart,
                    oldLines: header.oldLines,
                    newStart: header.newStart,
                    newLines: header.newLines,
                    context: header.context,
                    lines: []
                )
                continue
            }

            guard current != nil else { continue }
            let marker = line.first
            let text = marker == nil ? "" : String(line.dropFirst())

            switch marker {
            case "+":
                current?.lines.append(UnifiedDiffLine(kind: .add, oldNumber: nil, newNumber: newNumber, text: text))
                newNumber += 1
                newRemaining -= 1
            case "-":
                current?.lines.append(UnifiedDiffLine(kind: .delete, oldNumber: oldNumber, newNumber: nil, text: text))
                oldNumber += 1
                oldRemaining -= 1
            case "\\":
                continue
            default:
                current?.lines.append(UnifiedDiffLine(kind: .context, oldNumber: oldNumber, newNumber: newNumber, text: text))
                oldNumber += 1
                newNumber += 1
                oldRemaining -= 1
                newRemaining -= 1
            }
        }

        if let current {
            hunks.append(current)
        }
        return hunks
    }

    private static func parseHeader(_ line: String) -> HunkHeader? {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = hunkHeaderRegex.firstMatch(in: line, range: range),
              let oldStart = intValue(in: line, match: match, index: 1),
              let newStart = intValue(in: line, match: match, index: 3)
        else { return nil }
        return HunkHeader(
            oldStart: oldStart,
            oldLines: intValue(in: line, match: match, index: 2) ?? 1,
            newStart: newStart,
            newLines: intValue(in: line, match: match, index: 4) ?? 1,
            context: stringValue(in: line, match: match, index: 5) ?? ""
        )
    }

    private static func intValue(in line: String, match: NSTextCheckingResult, index: Int) -> Int? {
        stringValue(in: line, match: match, index: index).flatMap(Int.init)
    }

    private static func stringValue(in line: String, match: NSTextCheckingResult, index: Int) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let nsRange = match.range(at: index)
        guard nsRange.location != NSNotFound,
              let range = Range(nsRange, in: line)
        else { return nil }
        return String(line[range])
    }

    private struct HunkHeader {
        var oldStart: Int
        var oldLines: Int
        var newStart: Int
        var newLines: Int
        var context: String
    }
}
