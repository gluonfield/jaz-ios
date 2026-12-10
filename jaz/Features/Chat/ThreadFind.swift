import SwiftUI
import UIKit

nonisolated struct FindMatch: Hashable, Sendable {
    var id: String
    var occurrence: Int
}

nonisolated struct ThreadFindTarget: Hashable, Sendable {
    var query: FindQuery
    var match: FindMatch
    var revision: UUID
}

/// One entry per matching row, with absolute hit ordinals in transcript order.
struct ThreadFindMatches {
    struct Row {
        let id: String
        let count: Int
    }

    private let rows: [Row]
    private let ranges: [String: Range<Int>]
    let count: Int

    init(_ rows: [Row] = []) {
        var ordered: [Row] = []
        var ranges: [String: Range<Int>] = [:]
        var count = 0
        for row in rows where row.count > 0 && ranges[row.id] == nil {
            ranges[row.id] = count..<(count + row.count)
            ordered.append(row)
            count += row.count
        }
        self.rows = ordered
        self.ranges = ranges
        self.count = count
    }

    func contains(_ id: String) -> Bool {
        ranges[id] != nil
    }

    func index(of match: FindMatch) -> Int? {
        guard let range = ranges[match.id], (0..<range.count).contains(match.occurrence) else { return nil }
        return range.lowerBound + match.occurrence
    }

    func match(at index: Int) -> FindMatch? {
        guard (0..<count).contains(index) else { return nil }
        var remaining = index
        for row in rows {
            if remaining < row.count { return FindMatch(id: row.id, occurrence: remaining) }
            remaining -= row.count
        }
        return nil
    }
}

struct ThreadFindSelection {
    private(set) var selected: FindMatch?
    private(set) var revision = UUID()

    func index(in matches: ThreadFindMatches) -> Int? {
        guard matches.count > 0 else { return nil }
        return selected.flatMap(matches.index(of:)) ?? 0
    }

    mutating func retain(_ match: FindMatch?) {
        selected = match
    }

    mutating func move(by step: Int, in matches: ThreadFindMatches) {
        guard let index = index(in: matches) else { return }
        selected = matches.match(at: (index + step + matches.count) % matches.count)
        revision = UUID()
    }
}

struct ThreadFindResults {
    static let empty = Self(query: FindQuery(""), matches: ThreadFindMatches(), selection: ThreadFindSelection())

    let query: FindQuery
    let matches: ThreadFindMatches
    let activeIndex: Int?
    let target: ThreadFindTarget?

    init(query: FindQuery, matches: ThreadFindMatches, selection: ThreadFindSelection) {
        self.query = query
        self.matches = matches
        activeIndex = selection.index(in: matches)
        target = activeIndex.flatMap(matches.match(at:)).map {
            ThreadFindTarget(query: query, match: $0, revision: selection.revision)
        }
    }

    func highlight(for id: String) -> TextFindHighlight? {
        guard matches.contains(id) else { return nil }
        let active = target.flatMap { $0.match.id == id ? $0 : nil }
        return TextFindHighlight(
            query: query.text,
            active: active != nil,
            activeOccurrence: active?.match.occurrence,
            target: active
        )
    }

    func state(for id: String) -> FindMatchState {
        guard matches.contains(id) else { return .none }
        return target?.match.id == id ? .active : .passive
    }
}

extension EnvironmentValues {
    @Entry var threadFindScroll: ThreadFindScroll?
}

/// Mount an offscreen row before starting the glyph scroll. A newer command
/// or a user drag cancels the current command, including its settling check.
final class ThreadFindScroll {
    private weak var candidate: TranscriptTextView?
    private var request: Task<Void, Never>?

    func clear() {
        request?.cancel()
        request = nil
    }

    func select(_ target: ThreadFindTarget, animated: Bool, mount: @escaping () -> Void) {
        clear()
        request = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            if self?.glyph(for: target) == nil { mount() }

            // A lazy row may be created before TextKit has measured its line.
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(2))
            while !Task.isCancelled, clock.now < deadline {
                if let glyph = self?.glyph(for: target) {
                    glyph.reveal(animated: animated)
                    // A late lazy-stack measurement can shift a row after the
                    // initial scroll. Check the actual glyph once it settles.
                    if animated { try? await clock.sleep(for: .milliseconds(300)) }
                    guard !Task.isCancelled else { return }
                    if let settled = self?.glyph(for: target), !settled.isVisible {
                        settled.reveal(animated: false)
                    }
                    return
                }
                try? await clock.sleep(for: .milliseconds(16))
            }
        }
    }

    func register(_ view: TranscriptTextView) {
        if view.findTarget != nil { candidate = view }
    }

    private func glyph(for target: ThreadFindTarget) -> FindGlyph? {
        guard let candidate, candidate.findTarget == target else { return nil }
        return FindGlyph(view: candidate)
    }
}

private struct FindGlyph {
    let view: TranscriptTextView
    let rect: CGRect
    let scrollViews: [UIScrollView]

    init?(view: TranscriptTextView) {
        guard view.window != nil, view.bounds.width > 0, view.bounds.height > 0,
              let range = view.findRange,
              let start = view.position(from: view.beginningOfDocument, offset: range.location),
              let end = view.position(from: start, offset: range.length),
              let textRange = view.textRange(from: start, to: end) else { return nil }
        let rect = view.firstRect(for: textRange)
        guard !rect.isEmpty, !rect.isInfinite, !rect.isNull else { return nil }
        let scrollViews = sequence(first: view.superview, next: { $0?.superview }).compactMap { $0 as? UIScrollView }
        guard let transcript = scrollViews.last, transcript.bounds.height > 0, transcript.contentSize.height > 0 else {
            return nil
        }
        self.view = view
        self.rect = rect
        self.scrollViews = scrollViews
    }

    var isVisible: Bool {
        scrollViews.allSatisfy { scroll in
            let local = view.convert(rect, to: scroll)
            let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
            return viewport.contains(CGPoint(x: local.midX, y: local.midY))
        }
    }

    func reveal(animated: Bool) {
        for scroll in scrollViews {
            let local = view.convert(rect, to: scroll)
            let inset = scroll.adjustedContentInset
            let viewport = scroll.bounds.inset(by: inset)
            let maxX = max(-inset.left, scroll.contentSize.width - scroll.bounds.width + inset.right)
            let maxY = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
            let x = min(maxX, max(-inset.left, local.midX - viewport.width / 2 - inset.left))
            let y = scroll === scrollViews.last
                ? min(maxY, max(-inset.top, local.midY - viewport.height / 2 - inset.top))
                : scroll.contentOffset.y
            let offset = CGPoint(x: x, y: y)
            if offset != scroll.contentOffset {
                scroll.setContentOffset(offset, animated: animated)
            }
        }
    }
}
