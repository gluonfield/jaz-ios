import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// How the queue panel lets the reader reorder: by holding any part of any
/// row, with no handles drawn.
@MainActor
final class QueuedPromptListReorderTests: XCTestCase {
    func testEveryRowLiftsFromAnywhereWithoutHandles() async throws {
        let prompts = ["First queued", "Second queued", "Third queued"].enumerated().map { index, text in
            var message = QueuedMessage(text: text)
            message.id = "queued-\(index)"
            return message
        }
        let shown = try showInWindow(
            QueuedPromptListView(
                prompts: prompts,
                allowedActions: ["reorder", "steer", "edit", "delete"],
                onSteer: { _ in nil },
                onDelete: { _ in nil },
                onEdit: { _, _ in nil },
                onReorder: { _ in nil }
            ),
            size: CGSize(width: 402, height: 600)
        )
        defer { shown.window.isHidden = true }
        let settled = await layoutSettles(shown.window) {
            shown.window.descendants(of: UICollectionView.self).first?.visibleCells.count == prompts.count
        }
        XCTAssertTrue(settled)
        let list = try XCTUnwrap(shown.window.descendants(of: UICollectionView.self).first)
        XCTAssertFalse(list.isEditing, "The queue shows reorder handles")

        let drag = try XCTUnwrap(list.interactions.compactMap { $0 as? UIDragInteraction }.first)
        for item in prompts.indices {
            let cell = try XCTUnwrap(list.cellForItem(at: IndexPath(item: item, section: 0)))
            for x in [24, cell.bounds.midX, cell.bounds.maxX - 70] {
                let press = cell.convert(CGPoint(x: x, y: cell.bounds.midY), to: shown.window)
                let lifted = drag.delegate?.dragInteraction(drag, itemsForBeginning: HeldDragSession(at: press, in: shown.window)) ?? []
                XCTAssertFalse(lifted.isEmpty, "Holding row \(item) at x \(Int(x)) does not pick it up")
            }
        }
    }
}

/// A press held at one point of a window, as the drag interaction receives it.
private final class HeldDragSession: NSObject, UIDragSession {
    private let point: CGPoint
    private weak var window: UIWindow?
    var localContext: Any?
    var items: [UIDragItem] = []
    var allowsMoveOperation = true
    var isRestrictedToDraggingApplication = true

    init(at point: CGPoint, in window: UIWindow) {
        self.point = point
        self.window = window
    }

    func location(in view: UIView) -> CGPoint {
        view.convert(point, from: window)
    }

    func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool {
        false
    }

    func canLoadObjects(ofClass aClass: any NSItemProviderReading.Type) -> Bool {
        false
    }
}
