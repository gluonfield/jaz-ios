import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class ThreadPlanPresentationTests: XCTestCase {
    func testToolbarOpensPlanAndAnOutsideTapDismissesIt() async throws {
        let plan = PlanSurface(
            key: "progress:thread",
            title: "Progress",
            entries: [
                PlanEntry(content: "Review the chat and search layouts", status: "completed"),
                PlanEntry(content: "Align the composer and search heights", status: "completed"),
                PlanEntry(content: "Verify the thread UI on iPhone", status: "in_progress"),
                PlanEntry(content: "Run the Release build", status: "pending")
            ],
            awaitingApproval: false,
            approvalSessionID: nil,
            strikeCompleted: false
        )
        defer { AccessibilityAutomation.restore() }

        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let view = NavigationStack {
                ThreadPlanFixture()
                    .modifier(ThreadPlanPresentation(plan: plan))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ThreadToolbar(onNewChat: {}) }
            }
            let (window, _) = try showInWindow(view)
            defer { window.isHidden = true }
            window.overrideUserInterfaceStyle = style

            let label = "Verify the thread UI on iPhone"
            if !(await window.activate(label, within: .seconds(1))) {
                let toolbarFrame = await window.accessibilityFrame(of: label)
                let frame = try XCTUnwrap(toolbarFrame)
                let point = window.convert(CGPoint(x: frame.midX, y: frame.midY), from: nil)
                let tapped = await SyntheticFinger.tap(point, in: window)
                XCTAssertTrue(tapped)
            }
            let text = try await recognizedText(in: window, showing: "2 of 4 complete")
            XCTAssertTrue(text.contains("2 of 4 complete"), text)
            let closeFrame = await window.accessibilityFrame(of: "Close plan")
            XCTAssertNotNil(closeFrame)

            if let directory = ProcessInfo.processInfo.environment["JAZ_PARITY_SCREENSHOT_DIR"] {
                // Capture the card after its entrance spring settles.
                try await Task.sleep(for: .milliseconds(450))
                let path = URL(fileURLWithPath: directory).appendingPathComponent("plan-card-\(appearance).png")
                try XCTUnwrap(window.picture().pngData()).write(to: path, options: .atomic)
            }

            let outside = CGPoint(x: window.bounds.midX, y: window.bounds.height * 0.75)
            let tapped = await SyntheticFinger.tap(outside, in: window)
            XCTAssertTrue(tapped)
            let dismissed = await settles { !window.containsAccessibilityElement("Close plan") }
            XCTAssertTrue(dismissed)
        }
    }
}

private struct ThreadPlanFixture: View {
    @FocusState private var focused: Bool

    var body: some View {
        ThreadScaffold {
            ScrollView {
                Text("Polish the New Chat and thread layout.")
                    .transcriptColumn()
                    .foregroundStyle(JazTheme.ink)
            }
        } dock: {
            ComposerBar(
                text: .constant(""), focus: $focused, placeholder: "Reply to jaz",
                attachmentSource: .constant(nil), planRequested: .constant(false),
                offersPlan: true, action: .stop(stopping: false, {}), micDisabled: false,
                onRecord: {}
            ) {} accessories: {}
            .padding(.horizontal, 12)
        }
        .background(JazTheme.bg.ignoresSafeArea())
    }
}
