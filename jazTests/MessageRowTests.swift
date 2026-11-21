import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// Where a bot chat's bubbles sit in their row.
@MainActor
final class MessageRowTests: XCTestCase {
    func testASentMessageHugsItsWordsOnTheRightUpToItsShareOfTheRow() async throws {
        let long = String(repeating: "The press line ran its second shift. ", count: 6)
        let shown = try showInWindow(
            VStack(spacing: 0) {
                UserMessageView(text: "ok", attachments: [], look: .sent)
                UserMessageView(text: long, attachments: [], look: .sent)
                Spacer()
            },
            size: CGSize(width: 300, height: 600)
        )
        defer { shown.window.isHidden = true }
        let settled = await layoutSettles(shown.window) {
            shown.window.descendants(of: UITextView.self).count == 2
        }
        XCTAssertTrue(settled)
        let inset = MessageBubbleLook.sent.inset
        let frames = shown.window.descendants(of: UITextView.self)
            .map { $0.superview?.convert($0.frame, to: shown.window) ?? $0.frame }
            .sorted { $0.minY < $1.minY }
        XCTAssertEqual(frames[0].maxX, 300 - inset, accuracy: 0.5)
        XCTAssertLessThan(frames[0].width, 40)
        XCTAssertEqual(frames[1].maxX, 300 - inset, accuracy: 0.5)
        XCTAssertLessThanOrEqual(frames[1].width, 300 * 0.84 - inset * 2 + 0.5)
        XCTAssertGreaterThan(frames[1].width, 300 * 0.6)
    }
}
