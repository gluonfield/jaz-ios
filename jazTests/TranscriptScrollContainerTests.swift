import Combine
import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class TranscriptScrollContainerTests: XCTestCase {
    func testMixedHeightTranscriptOpensAtItsMeasuredBottom() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }

        let openedAtBottom = await eventually(fixture) {
            fixture.scrollView.isAtBottom && fixture.model.frames["row-13"] != nil
        }

        XCTAssertTrue(openedAtBottom, fixture.scrollView.geometryDescription)
        assertWithinScrollBounds(fixture.scrollView)
        XCTAssertEqual(
            try XCTUnwrap(fixture.model.frames["row-13"]).maxY,
            fixture.visibleBottom,
            accuracy: 2
        )
    }

    func testFollowingStaysWithinBoundsAfterContentGrowsAndCollapses() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        let openedAtBottom = await eventually(fixture) { fixture.scrollView.isAtBottom }
        XCTAssertTrue(openedAtBottom)
        let originalHeight = fixture.scrollView.contentSize.height

        fixture.model.rows[13].text += String(repeating: "\nTool output with another measured line.", count: 45)
        let followedGrowth = await eventually(fixture) {
            fixture.scrollView.contentSize.height > originalHeight + 300 && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(followedGrowth, fixture.scrollView.geometryDescription)
        assertWithinScrollBounds(fixture.scrollView)

        fixture.model.rows[13].text = "Finished."
        let followedCollapse = await eventually(fixture) {
            fixture.scrollView.contentSize.height < originalHeight && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(followedCollapse, fixture.scrollView.geometryDescription)
        assertWithinScrollBounds(fixture.scrollView)
    }

    func testReadingPositionSurvivesTailUpdates() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        fixture.model.policy.stopFollowing()
        fixture.model.position.scrollTo(id: "row-7", anchor: .top)
        let reachedReadingPosition = await eventually(fixture) {
            fixture.model.frames["row-7"].map { abs($0.minY - fixture.visibleTop) < 2 } == true
        }
        XCTAssertTrue(reachedReadingPosition)
        let readingY = try XCTUnwrap(fixture.model.frames["row-7"]).minY
        let originalHeight = fixture.scrollView.contentSize.height

        fixture.model.rows += TranscriptScrollHarnessModel.rows(in: 14..<22)
        let appended = await eventually(fixture) {
            fixture.scrollView.contentSize.height > originalHeight + 100
        }
        XCTAssertTrue(appended)
        XCTAssertEqual(try XCTUnwrap(fixture.model.frames["row-7"]).minY, readingY, accuracy: 2)
        XCTAssertFalse(fixture.scrollView.isAtBottom)

        let heightBeforeStreaming = fixture.scrollView.contentSize.height
        fixture.model.rows[21].text += String(repeating: "\nAnother tool result arrived.", count: 45)
        let streamed = await eventually(fixture) {
            fixture.scrollView.contentSize.height > heightBeforeStreaming + 300
        }
        XCTAssertTrue(streamed)
        XCTAssertEqual(try XCTUnwrap(fixture.model.frames["row-7"]).minY, readingY, accuracy: 2)

        fixture.model.rows[21].text = "Finished."
        let collapsed = await eventually(fixture) {
            fixture.scrollView.contentSize.height < heightBeforeStreaming
        }
        XCTAssertTrue(collapsed)
        XCTAssertEqual(try XCTUnwrap(fixture.model.frames["row-7"]).minY, readingY, accuracy: 2)
        XCTAssertFalse(fixture.scrollView.isAtBottom)
        XCTAssertFalse(fixture.model.policy.isFollowing)
    }

    func testViewportResizeKeepsTheBottomEdgeWhileReadingAndFollowing() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        fixture.model.policy.stopFollowing()
        fixture.model.position.scrollTo(id: "row-7", anchor: .top)
        let reachedReadingPosition = await eventually(fixture) {
            fixture.model.frames["row-7"].map { abs($0.minY - fixture.visibleTop) < 2 } == true
        }
        XCTAssertTrue(reachedReadingPosition)
        let readingY = try XCTUnwrap(fixture.model.frames["row-7"]).minY
        let edgeRow = try XCTUnwrap(
            fixture.model.frames
                .filter { $0.value.maxY <= fixture.visibleBottom }
                .max { $0.value.maxY < $1.value.maxY }?
                .key
        )
        let edgeGap = fixture.visibleBottom - (try XCTUnwrap(fixture.model.frames[edgeRow])).maxY

        // Like the keyboard opening: the text just above the bottom edge stays there.
        fixture.model.viewportHeight = 390
        let keptBottomEdge = await eventually(fixture) {
            abs((fixture.visibleBottom - fixture.visibleTop) - 390) <= 2 &&
                fixture.model.frames[edgeRow].map { abs((fixture.visibleBottom - $0.maxY) - edgeGap) < 2 } == true
        }
        XCTAssertTrue(keptBottomEdge, fixture.scrollView.geometryDescription)
        XCTAssertFalse(fixture.model.policy.isFollowing)

        // Like the keyboard closing: the reader is back where they were.
        fixture.model.viewportHeight = 600
        let restoredReading = await eventually(fixture) {
            abs((fixture.visibleBottom - fixture.visibleTop) - 600) <= 2 &&
                fixture.model.frames["row-7"].map { abs($0.minY - readingY) < 2 } == true
        }
        XCTAssertTrue(restoredReading, fixture.scrollView.geometryDescription)

        fixture.model.policy.resumeFollowing()
        fixture.model.position.scrollTo(edge: .bottom)
        let resumedFollowing = await eventually(fixture) { fixture.scrollView.isAtBottom }
        XCTAssertTrue(resumedFollowing)

        fixture.model.viewportHeight = 390
        let resizedWhileFollowing = await eventually(fixture) {
            abs((fixture.visibleBottom - fixture.visibleTop) - 390) <= 2 && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(resizedWhileFollowing, fixture.scrollView.geometryDescription)
        assertWithinScrollBounds(fixture.scrollView)
    }

    func testShortTranscriptStaysStillWhenContentArrivesBelow() async throws {
        let fixture = try await hostedTranscript(rows: [
            .init(id: "row-0", text: "Is there a way to show connected sidebar apps on mobile?"),
            .init(id: "row-1", text: "Working")
        ])
        defer { fixture.close() }
        let laidOut = await eventually(fixture) { fixture.model.frames["row-1"] != nil }
        XCTAssertTrue(laidOut)
        let top = try XCTUnwrap(fixture.model.frames["row-0"]).minY
        fixture.model.topEdges = []

        // Like an activity row arriving under the first message of a new thread.
        fixture.model.rows.insert(.init(id: "row-2", text: "Ran a command"), at: 1)
        let settled = await eventually(fixture) { fixture.model.frames["row-2"] != nil }
        XCTAssertTrue(settled)
        try await Task.sleep(for: .milliseconds(500))

        let drift = fixture.model.topEdges.map { abs($0 - top) }.max() ?? 0
        XCTAssertLessThan(drift, 1, "The first message moved \(drift)pt while content arrived below it")
    }

    private func hostedTranscript(
        rows: [TranscriptScrollHarnessModel.Row]? = nil
    ) async throws -> TranscriptScrollFixture {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = TranscriptScrollHarnessModel()
        if let rows {
            model.rows = rows
        }
        let host = UIHostingController(rootView: TranscriptScrollHarness(model: model))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        window.rootViewController = host
        window.isHidden = false
        var scrollView: UIScrollView?
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while scrollView == nil && ContinuousClock.now < deadline {
            host.view.layoutIfNeeded()
            scrollView = window.firstDescendant(of: UIScrollView.self)
            try await Task.sleep(for: .milliseconds(10))
        }
        if scrollView == nil {
            window.isHidden = true
            window.rootViewController = nil
        }
        return TranscriptScrollFixture(
            model: model,
            host: host,
            window: window,
            scrollView: try XCTUnwrap(scrollView)
        )
    }

    private func eventually(
        _ fixture: TranscriptScrollFixture,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        var matchedSince: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            fixture.host.view.setNeedsLayout()
            fixture.host.view.layoutIfNeeded()
            if condition() {
                if let matchedSince, matchedSince.duration(to: .now) >= .milliseconds(100) {
                    return true
                }
                if matchedSince == nil {
                    matchedSince = .now
                }
            } else {
                matchedSince = nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func assertWithinScrollBounds(_ scrollView: UIScrollView) {
        XCTAssertLessThanOrEqual(scrollView.contentOffset.y, scrollView.bottomOffset + 2)
        XCTAssertGreaterThanOrEqual(scrollView.contentOffset.y, -scrollView.adjustedContentInset.top - 2)
    }
}

@MainActor
private final class TranscriptScrollHarnessModel: ObservableObject {
    struct Row: Identifiable {
        let id: String
        var text: String
    }

    @Published var rows = rows(in: 0..<14)
    @Published var policy = TranscriptScrollPolicy()
    @Published var position = ScrollPosition(idType: String.self)
    @Published var viewportHeight: CGFloat = 600
    var frames: [String: CGRect] = [:]
    /// Every laid-out top edge of the first row, in order.
    var topEdges: [CGFloat] = []

    static func rows(in range: Range<Int>) -> [Row] {
        range.map { index in
            Row(
                id: "row-\(index)",
                text: "Message \(index). " + String(
                    repeating: "The robot arm follows the trajectory while the controller reports its position. ",
                    count: index.isMultiple(of: 3) ? 18 : 2
                )
            )
        }
    }
}

private struct TranscriptScrollHarness: View {
    @ObservedObject var model: TranscriptScrollHarnessModel
    @State private var isNearBottom = true

    var body: some View {
        TranscriptScrollContainer(
            position: $model.position,
            isNearBottom: $isNearBottom,
            sizeChangeAnchor: model.policy.sizeChangeAnchor,
            onUserInteraction: { model.policy.stopFollowing() },
            onTap: {}
        ) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(model.rows) { row in
                    Text(row.text)
                        .font(.system(size: 17))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { frame in
                            model.frames[row.id] = frame
                            if row.id == model.rows.first?.id {
                                model.topEdges.append(frame.minY)
                            }
                        }
                        .onDisappear {
                            model.frames.removeValue(forKey: row.id)
                        }
                        .id(row.id)
                }
            }
            .scrollTargetLayout()
        }
        .frame(height: model.viewportHeight, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

@MainActor
private struct TranscriptScrollFixture {
    let model: TranscriptScrollHarnessModel
    let host: UIHostingController<TranscriptScrollHarness>
    let window: UIWindow
    let scrollView: UIScrollView

    var visibleTop: CGFloat {
        scrollView.convert(scrollView.bounds, to: window).minY + scrollView.adjustedContentInset.top
    }

    var visibleBottom: CGFloat {
        scrollView.convert(scrollView.bounds, to: window).maxY - scrollView.adjustedContentInset.bottom
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

private extension UIView {
    func firstDescendant<ViewType: UIView>(of type: ViewType.Type) -> ViewType? {
        if let match = self as? ViewType {
            return match
        }
        for child in subviews {
            if let match = child.firstDescendant(of: type) {
                return match
            }
        }
        return nil
    }
}

private extension UIScrollView {
    var bottomOffset: CGFloat {
        max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    var isAtBottom: Bool {
        abs(contentOffset.y - bottomOffset) <= 2
    }

    var geometryDescription: String {
        "offset=\(contentOffset.y), content=\(contentSize.height), viewport=\(bounds.height), insets=\(adjustedContentInset)"
    }
}
