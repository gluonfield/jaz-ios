import Combine
import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class TranscriptScrollContainerTests: XCTestCase {
    func testActiveToolDisclosureCollapsesAndExpandsContinuously() async throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "This test measures the disclosure's full-motion animation")
        let model = ToolDisclosureMotionModel()
        let (window, host) = try showInWindow(ToolDisclosureMotionHarness(model: model), size: CGSize(width: 390, height: 700))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let ready = await layoutSettles(host.view) {
            host.view.descendants(of: UIScrollView.self).first?.isAtBottom == true && model.marker.window != nil
        }
        XCTAssertTrue(ready)
        try await Task.sleep(for: .milliseconds(400))
        for revealed in [false, true] {
            let initialY = model.marker.presentationY(in: window)
            var samples = [initialY]
            // Find revelation uses the real disclosure's layout and transition,
            // with the same transaction as its expand/collapse button.
            withAnimation(.easeOut(duration: 0.18)) {
                model.revealed = revealed
            }
            for _ in 0..<50 {
                try await Task.sleep(for: .milliseconds(10))
                samples.append(model.marker.presentationY(in: window))
            }
            let direction: CGFloat = revealed ? -1 : 1
            let progress = samples.map { ($0 - initialY) * direction }
            let travel = try XCTUnwrap(progress.last)
            XCTAssertGreaterThan(travel, 80)
            XCTAssertGreaterThan(progress.filter { $0 > 2 && $0 < travel - 2 }.count, 3)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(progress.min()), -2, "Disclosure moved the wrong way: \(samples)")
            let largestBackstep = zip(progress, progress.dropFirst()).map { $0 - $1 }.max() ?? 0
            XCTAssertLessThan(largestBackstep, 2, "Disclosure jumped ahead and reversed: \(samples)")
        }
    }

    func testMixedHeightTranscriptOpensAtItsMeasuredBottom() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }

        let openedAtBottom = await layoutSettles(fixture.host.view) {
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
        let openedAtBottom = await layoutSettles(fixture.host.view) { fixture.scrollView.isAtBottom }
        XCTAssertTrue(openedAtBottom)
        let originalHeight = fixture.scrollView.contentSize.height

        fixture.model.rows[13].text += String(repeating: "\nTool output with another measured line.", count: 45)
        let followedGrowth = await layoutSettles(fixture.host.view) {
            fixture.scrollView.contentSize.height > originalHeight + 300 && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(followedGrowth, fixture.scrollView.geometryDescription)
        assertWithinScrollBounds(fixture.scrollView)

        fixture.model.rows[13].text = "Finished."
        let followedCollapse = await layoutSettles(fixture.host.view) {
            fixture.scrollView.contentSize.height < originalHeight && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(followedCollapse, fixture.scrollView.geometryDescription)
        assertWithinScrollBounds(fixture.scrollView)
    }

    func testAScrollWithoutAFingerMovesAFollowingTranscript() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        let openedAtBottom = await layoutSettles(fixture.host.view) { fixture.scrollView.isAtBottom }
        XCTAssertTrue(openedAtBottom)
        let target = fixture.scrollView.contentOffset.y - 300

        // Like VoiceOver bringing a focused earlier message into view: no
        // finger on the screen, so the transcript still follows.
        fixture.scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: false)

        let stayed = await layoutSettles(fixture.host.view) {
            abs(fixture.scrollView.contentOffset.y - target) < 1
        }
        XCTAssertTrue(stayed, fixture.scrollView.geometryDescription)

        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            fixture.host.present(cover, animated: false) {
                continuation.resume()
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            cover.dismiss(animated: false) {
                continuation.resume()
            }
        }
        let returned = await layoutSettles(fixture.host.view) {
            abs(fixture.scrollView.contentOffset.y - target) < 1
        }
        XCTAssertTrue(returned, fixture.scrollView.geometryDescription)

        // What arrives next leaves the reader where VoiceOver put them.
        fixture.model.rows.append(contentsOf: TranscriptScrollHarnessModel.rows(in: 14..<17))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(fixture.scrollView.contentOffset.y, target, accuracy: 1, fixture.scrollView.geometryDescription)
    }

    /// SwiftUI follows growth only from the edge itself, so a transcript a
    /// point short of it has to be brought back before the next message.
    func testATranscriptRestingJustShortOfItsEdgeStillFollowsNewContent() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        let openedAtBottom = await layoutSettles(fixture.host.view) { fixture.scrollView.isAtBottom }
        XCTAssertTrue(openedAtBottom)
        let originalHeight = fixture.scrollView.contentSize.height

        fixture.scrollView.setContentOffset(CGPoint(x: 0, y: fixture.scrollView.bottomOffset - 1), animated: false)
        try await Task.sleep(for: .milliseconds(600))
        fixture.model.rows.append(contentsOf: TranscriptScrollHarnessModel.rows(in: 14..<17))

        let followed = await layoutSettles(fixture.host.view) {
            fixture.scrollView.contentSize.height > originalHeight + 100 && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(followed, fixture.scrollView.geometryDescription)
    }

    /// A navigation bar's inset arrives after the transcript was anchored,
    /// and UIKit carries the offset up for it: nobody chose that position.
    func testAnOffsetCarriedUpAsABarArrivesReturnsToTheBottom() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        let openedAtBottom = await layoutSettles(fixture.host.view) { fixture.scrollView.isAtBottom }
        XCTAssertTrue(openedAtBottom)

        let inset = fixture.scrollView.adjustedContentInset.top

        fixture.model.topBar = 60
        fixture.scrollView.setContentOffset(CGPoint(x: 0, y: fixture.scrollView.contentOffset.y - 150), animated: false)

        let returned = await layoutSettles(fixture.host.view) {
            fixture.scrollView.adjustedContentInset.top > inset && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(returned, fixture.scrollView.geometryDescription)
    }

    func testReadingPositionSurvivesTailUpdates() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        fixture.model.policy.stopFollowing()
        fixture.model.position.scrollTo(id: "row-7", anchor: .top)
        let reachedReadingPosition = await layoutSettles(fixture.host.view) {
            fixture.model.frames["row-7"].map { abs($0.minY - fixture.visibleTop) < 2 } == true
        }
        XCTAssertTrue(reachedReadingPosition)
        let readingY = try XCTUnwrap(fixture.model.frames["row-7"]).minY
        let originalHeight = fixture.scrollView.contentSize.height

        fixture.model.rows += TranscriptScrollHarnessModel.rows(in: 14..<22)
        let appended = await layoutSettles(fixture.host.view) {
            fixture.scrollView.contentSize.height > originalHeight + 100
        }
        XCTAssertTrue(appended)
        XCTAssertEqual(try XCTUnwrap(fixture.model.frames["row-7"]).minY, readingY, accuracy: 2)
        XCTAssertFalse(fixture.scrollView.isAtBottom)

        let heightBeforeStreaming = fixture.scrollView.contentSize.height
        fixture.model.rows[21].text += String(repeating: "\nAnother tool result arrived.", count: 45)
        let streamed = await layoutSettles(fixture.host.view) {
            fixture.scrollView.contentSize.height > heightBeforeStreaming + 300
        }
        XCTAssertTrue(streamed)
        XCTAssertEqual(try XCTUnwrap(fixture.model.frames["row-7"]).minY, readingY, accuracy: 2)

        fixture.model.rows[21].text = "Finished."
        let collapsed = await layoutSettles(fixture.host.view) {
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
        XCTAssertFalse(fixture.scrollView.scrollsToTop)
        fixture.model.policy.stopFollowing()
        fixture.model.position.scrollTo(id: "row-7", anchor: .top)
        let reachedReadingPosition = await layoutSettles(fixture.host.view) {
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
        let keptBottomEdge = await layoutSettles(fixture.host.view) {
            abs((fixture.visibleBottom - fixture.visibleTop) - 390) <= 2 &&
                fixture.model.frames[edgeRow].map { abs((fixture.visibleBottom - $0.maxY) - edgeGap) < 2 } == true
        }
        XCTAssertTrue(keptBottomEdge, fixture.scrollView.geometryDescription)
        XCTAssertFalse(fixture.model.policy.isFollowing)

        // Like the keyboard closing: the reader is back where they were.
        fixture.model.viewportHeight = 600
        let restoredReading = await layoutSettles(fixture.host.view) {
            abs((fixture.visibleBottom - fixture.visibleTop) - 600) <= 2 &&
                fixture.model.frames["row-7"].map { abs($0.minY - readingY) < 2 } == true
        }
        XCTAssertTrue(restoredReading, fixture.scrollView.geometryDescription)

        fixture.model.policy.resumeFollowing()
        fixture.model.position.scrollTo(edge: .bottom)
        let resumedFollowing = await layoutSettles(fixture.host.view) { fixture.scrollView.isAtBottom }
        XCTAssertTrue(resumedFollowing)

        // If the native view is reconfigured, the next layout restores the transcript's setting.
        fixture.scrollView.scrollsToTop = true
        fixture.model.viewportHeight = 390
        let resizedWhileFollowing = await layoutSettles(fixture.host.view) {
            abs((fixture.visibleBottom - fixture.visibleTop) - 390) <= 2 && fixture.scrollView.isAtBottom
        }
        XCTAssertTrue(resizedWhileFollowing, fixture.scrollView.geometryDescription)
        assertWithinScrollBounds(fixture.scrollView)
        XCTAssertFalse(fixture.scrollView.scrollsToTop, "Resizing should restore the transcript's scroll-to-top setting")
    }

    func testShortTranscriptStaysStillWhenContentArrivesBelow() async throws {
        let fixture = try await hostedTranscript(rows: [
            .init(id: "row-0", text: "Is there a way to show connected sidebar apps on mobile?"),
            .init(id: "row-1", text: "Working")
        ])
        defer { fixture.close() }
        let laidOut = await layoutSettles(fixture.host.view) { fixture.model.frames["row-1"] != nil }
        XCTAssertTrue(laidOut)
        let top = try XCTUnwrap(fixture.model.frames["row-0"]).minY
        fixture.model.topEdges = []

        // Like an activity row arriving under the first message of a new thread.
        fixture.model.rows.insert(.init(id: "row-2", text: "Ran a command"), at: 1)
        let settled = await layoutSettles(fixture.host.view) { fixture.model.frames["row-2"] != nil }
        XCTAssertTrue(settled)
        try await Task.sleep(for: .milliseconds(500))

        let drift = fixture.model.topEdges.map { abs($0 - top) }.max() ?? 0
        XCTAssertLessThan(drift, 1, "The first message moved \(drift)pt while content arrived below it")
    }

    func testNearBottomThresholdAndScrollToBottomAction() async throws {
        let fixture = try await hostedTranscript()
        defer { fixture.close() }
        let opened = await layoutSettles(fixture.host.view) {
            fixture.scrollView.isAtBottom && fixture.model.isNearBottom
        }
        XCTAssertTrue(opened, fixture.scrollView.geometryDescription)

        let bottomY = fixture.scrollView.bottomOffset + fixture.scrollView.adjustedContentInset.top

        // Scrolling 50 pt up stays within the 80 pt near-bottom threshold.
        fixture.model.policy.stopFollowing()
        fixture.model.position.scrollTo(y: max(0, bottomY - 50))
        let stayedNearBottom = await layoutSettles(fixture.host.view) {
            !fixture.scrollView.isAtBottom && fixture.model.isNearBottom
        }
        XCTAssertTrue(stayedNearBottom, fixture.scrollView.geometryDescription)

        // Scrolling 300 pt up crosses the 80 pt threshold so the arrow shows.
        fixture.model.position.scrollTo(y: max(0, bottomY - 300))
        let leftBottom = await layoutSettles(fixture.host.view) {
            !fixture.model.isNearBottom
        }
        XCTAssertTrue(leftBottom, fixture.scrollView.geometryDescription)

        // Triggering scrollToBottom returns to the bottom edge and resumes following.
        fixture.model.policy.scrollToBottom(position: &fixture.model.position, reduceMotion: true)
        let returned = await layoutSettles(fixture.host.view) {
            fixture.scrollView.isAtBottom && fixture.model.isNearBottom && fixture.model.policy.isFollowing
        }
        XCTAssertTrue(returned, fixture.scrollView.geometryDescription)
    }

    private func hostedTranscript(
        rows: [TranscriptScrollHarnessModel.Row]? = nil
    ) async throws -> TranscriptScrollFixture {
        let model = TranscriptScrollHarnessModel()
        if let rows {
            model.rows = rows
        }
        let (window, host) = try showInWindow(TranscriptScrollHarness(model: model), size: CGSize(width: 390, height: 700))
        var scrollView: UIScrollView?
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while scrollView == nil && ContinuousClock.now < deadline {
            host.view.layoutIfNeeded()
            scrollView = window.descendants(of: UIScrollView.self).first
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

    private func assertWithinScrollBounds(_ scrollView: UIScrollView) {
        XCTAssertLessThanOrEqual(scrollView.contentOffset.y, scrollView.bottomOffset + 2)
        XCTAssertGreaterThanOrEqual(scrollView.contentOffset.y, -scrollView.adjustedContentInset.top - 2)
    }
}

@MainActor
private final class ToolDisclosureMotionModel: TranscriptScrollState {
    @Published var revealed = true
    let marker = UILabel()
}

private struct ToolDisclosureMotionHarness: View {
    @ObservedObject var model: ToolDisclosureMotionModel

    var body: some View {
        ScrollHarness(state: model) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 900)
                ToolDisclosureMotionMarker(view: model.marker).frame(height: 20)
                ToolRunDisclosure(
                    calls: [ACPToolCall(
                        id: "active-tool",
                        status: "in_progress",
                        toolName: "diagnostic_tool",
                        rawOutput: .string(String(repeating: "Measured tool output\n", count: 10))
                    )],
                    active: true,
                    findHighlight: model.revealed ? TextFindHighlight(query: "Measured", active: false, activeOccurrence: nil) : nil
                )
                Text("Working").frame(height: 40)
            }
        }
    }
}

private struct ToolDisclosureMotionMarker: UIViewRepresentable {
    var view: UILabel

    func makeUIView(context: Context) -> UILabel {
        view.text = "Before activity"
        return view
    }

    func updateUIView(_ uiView: UILabel, context: Context) {}
}

private extension UIView {
    func presentationY(in window: UIWindow) -> CGFloat {
        let presented = layer.presentation() ?? layer
        return presented.convert(presented.bounds, to: window.layer.presentation() ?? window.layer).minY
    }
}

@MainActor
private final class TranscriptScrollHarnessModel: TranscriptScrollState {
    struct Row: Identifiable {
        let id: String
        var text: String
    }

    @Published var rows = rows(in: 0..<14)
    /// The height of a bar above the transcript, as a navigation bar's inset.
    @Published var topBar: CGFloat = 0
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

    var body: some View {
        ScrollHarness(state: model) {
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
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: model.topBar)
        }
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
