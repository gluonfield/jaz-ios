import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class LinkLiftIntegrationTests: XCTestCase {
    func testHeldFileLinkLiftsThroughUIKit() throws {
        let text = MarkdownInlineStyle.attributedString("Read [report](/workspace/report.md)", fontSize: 16)
        let (window, _) = try showInWindow(SelectableText(text: text), size: CGSize(width: 393, height: 200))
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let view = try XCTUnwrap(window.descendants(of: UITextView.self).first)
        let label = (view.attributedText.string as NSString).range(of: "report")
        let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: label.location))
        let end = try XCTUnwrap(view.position(from: start, offset: label.length))
        let range = try XCTUnwrap(view.textRange(from: start, to: end))
        let rect = view.firstRect(for: range)
        let point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: window)
        let interaction = try XCTUnwrap(view.textDragInteraction)
        let items = interaction.delegate?.dragInteraction(interaction, itemsForBeginning: LinkDragSession(at: point, in: window)) ?? []
        XCTAssertEqual(items.count, 1)
        XCTAssertTrue(items.first?.itemProvider.canLoadObject(ofClass: NSURL.self) == true)
    }

    func testSelectedDecoratedLinksLiftThroughUIKit() throws {
        let text = MarkdownInlineStyle.attributedString("Read [one](/workspace/one.md) and [two](/workspace/two.md)", fontSize: 16)
        let (window, _) = try showInWindow(SelectableText(text: text), size: CGSize(width: 393, height: 200))
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let view = try XCTUnwrap(window.descendants(of: UITextView.self).first)
        view.becomeFirstResponder()
        view.selectedRange = NSRange(location: 0, length: view.attributedText.length)
        let range = try XCTUnwrap(view.selectedTextRange)
        let rect = view.firstRect(for: range)
        let point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: window)
        let interaction = try XCTUnwrap(view.textDragInteraction)
        let items = interaction.delegate?.dragInteraction(interaction, itemsForBeginning: LinkDragSession(at: point, in: window)) ?? []
        XCTAssertEqual(items.count, 1)
        XCTAssertTrue(items.first?.itemProvider.canLoadObject(ofClass: NSString.self) == true)
    }
}

@MainActor
private final class LinkDragSession: NSObject, UIDragSession {
    private let point: CGPoint
    private weak var window: UIWindow?
    var localContext: Any?
    var items: [UIDragItem] = []
    var allowsMoveOperation = false
    var isRestrictedToDraggingApplication = false
    init(at point: CGPoint, in window: UIWindow) {
        self.point = point
        self.window = window
    }
    func location(in view: UIView) -> CGPoint { view.convert(point, from: window) }
    func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool { false }
    func canLoadObjects(ofClass aClass: any NSItemProviderReading.Type) -> Bool { false }
}
