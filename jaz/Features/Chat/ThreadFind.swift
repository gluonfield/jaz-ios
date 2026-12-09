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

struct ThreadFindSelection {
    private var selected: FindMatch?
    private(set) var revision = UUID()

    func index(in matches: [FindMatch]) -> Int? {
        guard !matches.isEmpty else { return nil }
        return selected.flatMap { matches.firstIndex(of: $0) } ?? 0
    }

    mutating func retain(_ match: FindMatch?) {
        selected = match
    }

    mutating func move(by step: Int, in matches: [FindMatch]) {
        guard let index = index(in: matches) else { return }
        selected = matches[(index + step + matches.count) % matches.count]
        revision = UUID()
    }
}

struct ThreadFindResults {
    static let empty = Self(query: FindQuery(""), rowIDs: [], target: nil)

    var query: FindQuery
    var rowIDs: Set<String>
    var target: ThreadFindTarget?

    func highlight(for id: String) -> TextFindHighlight? {
        guard rowIDs.contains(id) else { return nil }
        let active = target.flatMap { $0.match.id == id ? $0 : nil }
        return TextFindHighlight(
            query: query.text,
            active: active != nil,
            activeOccurrence: active?.match.occurrence,
            target: active
        )
    }

    func state(for id: String) -> FindMatchState {
        guard rowIDs.contains(id) else { return .none }
        return target?.match.id == id ? .active : .passive
    }
}

extension EnvironmentValues {
    @Entry var threadFindScroll: ThreadFindScroll?
}

/// The transcript mounts a target's lazy turn if needed. The text view then
/// reveals the glyph range inside it, including the horizontal pane of a table
/// or code block. Restyling or laying out the same hit never reclaims scrolling.
final class ThreadFindScroll {
    private var pending: ThreadFindTarget?
    private weak var candidate: TranscriptTextView?
    private var animated = true
    private var mounting = false

    func clear() {
        pending = nil
        mounting = false
    }

    func select(
        _ target: ThreadFindTarget,
        animated: Bool,
        mount: @escaping (@escaping () -> Void) -> Void
    ) {
        pending = target
        self.animated = animated
        mounting = true
        DispatchQueue.main.async { [weak self] in
            guard let self, pending == target else { return }
            // SwiftUI may install the new text view in the same update that
            // changes the selected hit. Wait for that update before asking
            // the lazy transcript to seek to the enclosing turn.
            if let candidate, candidate.findTarget == target, candidate.window != nil, candidate.bounds.height > 0 {
                finishMounting(target)
            } else {
                mount { [weak self] in self?.finishMounting(target) }
            }
        }
    }

    func register(_ view: TranscriptTextView) {
        guard view.findTarget != nil else { return }
        candidate = view
        layout(view)
    }

    func layout(_ view: TranscriptTextView) {
        if candidate === view, !mounting, let pending, view.findTarget == pending {
            revealAfterLayout()
        }
    }

    private func finishMounting(_ target: ThreadFindTarget) {
        guard pending == target else { return }
        mounting = false
        revealAfterLayout()
    }

    private func revealAfterLayout() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !mounting, let pending, let candidate, candidate.findTarget == pending,
                  candidate.revealFindRange(animated: animated) else { return }
            clear()
        }
    }
}

private extension TranscriptTextView {
    func revealFindRange(animated: Bool) -> Bool {
        guard window != nil, bounds.width > 0, bounds.height > 0,
              let range = findRange,
              let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return false }
        let rect = firstRect(for: textRange)
        guard !rect.isEmpty, !rect.isInfinite, !rect.isNull else { return false }

        let scrollViews = sequence(first: superview, next: { $0?.superview }).compactMap { $0 as? UIScrollView }
        guard let transcript = scrollViews.last, transcript.bounds.height > 0, transcript.contentSize.height > 0 else {
            return false
        }
        for scroll in scrollViews {
            let local = convert(rect, to: scroll)
            let inset = scroll.adjustedContentInset
            let viewport = scroll.bounds.inset(by: inset)
            let maxX = max(-inset.left, scroll.contentSize.width - scroll.bounds.width + inset.right)
            let maxY = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
            let x = min(maxX, max(-inset.left, local.midX - viewport.width / 2 - inset.left))
            let y = scroll === transcript
                ? min(maxY, max(-inset.top, local.midY - viewport.height / 2 - inset.top))
                : scroll.contentOffset.y
            let offset = CGPoint(x: x, y: y)
            if offset != scroll.contentOffset {
                scroll.setContentOffset(offset, animated: animated)
            }
        }
        return true
    }
}
