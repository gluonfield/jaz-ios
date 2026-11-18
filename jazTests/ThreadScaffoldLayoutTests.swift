import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// How a thread page shares its height between the transcript and the dock.
@MainActor
final class ThreadScaffoldLayoutTests: XCTestCase {
    /// Above the keyboard there is little height. A long message with an
    /// image attached keeps every line and takes the height from the
    /// transcript, as the same message without the image does.
    func testAMessageWithAnAttachmentKeepsItsLinesAboveAShortTranscript() async throws {
        let roomy = try await messageHeight(windowHeight: 874)
        let short = try await messageHeight(windowHeight: 320)
        XCTAssertEqual(short, roomy, accuracy: 0.5, "The message field was squeezed to \(short) of \(roomy) points")
    }

    private func messageHeight(windowHeight: CGFloat) async throws -> CGFloat {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }
        let data = try XCTUnwrap(picture.pngData())
        let attachment = AttachmentUpload(name: "photo.png", mimeType: "image/png", size: data.count, data: data)
        let shown = try showInWindow(
            ThreadScaffold {
                Color.clear
            } dock: {
                VStack(spacing: 6) {
                    DraftAttachmentTiles(attachments: [attachment], onRemove: { _ in })
                    TextField("Message", text: .constant("One\nTwo\nThree\nFour\nFive\nSix"), axis: .vertical)
                        .lineLimit(1...6)
                }
            },
            size: CGSize(width: 402, height: windowHeight)
        )
        defer { shown.window.isHidden = true }
        var height: CGFloat = 0
        let settled = await layoutSettles(shown.window) {
            height = shown.window.descendants(of: UITextView.self).first?.bounds.height ?? 0
            return height > 0
        }
        XCTAssertTrue(settled)
        return height
    }
}
