import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class ThreadPlanPresentationTests: XCTestCase {
    private let activeStep = "Verify the thread UI on iPhone"
    private let pendingStep = "Run the Release build"

    func testCurrentStepPrefersActiveThenUnfinishedThenLastCompleted() {
        var plan = makePlan(activeStep: activeStep)
        XCTAssertEqual(ThreadPlanProgress(plan).currentStep?.entry.content, activeStep)

        plan.entries[2].status = "completed"
        XCTAssertEqual(ThreadPlanProgress(plan).currentStep?.entry.content, pendingStep)
        XCTAssertEqual(ThreadPlanProgress(plan).currentStep?.state, .pending)

        plan.entries[3].status = "completed"
        XCTAssertEqual(ThreadPlanProgress(plan).currentStep?.entry.content, pendingStep)
        XCTAssertEqual(ThreadPlanProgress(plan).currentStep?.state, .completed)

        plan.entries = []
        XCTAssertNil(ThreadPlanProgress(plan).currentStep)
    }

    func testAnchoredPlanOpensAndDismissesWithBackStillTappable() async throws {
        defer { AccessibilityAutomation.restore() }
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let (window, _) = try showInWindow(
                ThreadPlanFixture(plan: makePlan(activeStep: activeStep))
                    .environment(\.scenePhase, .active)
            )
            defer { window.isHidden = true }
            window.overrideUserInterfaceStyle = style
            window.makeKeyAndVisible()

            let step = try await assertToolbar(in: window, label: activeStep)
            let collapsed = try recognizedText(in: window)
            XCTAssertFalse(collapsed.contains(pendingStep), collapsed)
            attachPicture(of: window, named: "\(appearance)-collapsed")

            await openPlan(in: window, step: step)
            let first = try await frame(of: "Review the chat and search layouts", in: window)
            let second = try await frame(of: "Align the composer and search heights", in: window)
            let pending = try await frame(of: pendingStep, in: window)
            XCTAssertGreaterThan(first.minY, step.maxY)
            XCTAssertLessThan(first.minY - step.maxY, 30)
            XCTAssertEqual(first.minX, pending.minX, accuracy: 1)
            XCTAssertEqual(second.midY - first.midY, 27, accuracy: 1)
            XCTAssertEqual(pending.midY - first.midY, 81, accuracy: 2)
            let expanded = try recognizedText(in: window)
            XCTAssertFalse(expanded.contains("of 4 complete"), expanded)
            XCTAssertFalse(expanded.contains("In progress"), expanded)
            XCTAssertFalse(expanded.components(separatedBy: "\n").contains("Plan"), expanded)
            attachPicture(of: window, named: "\(appearance)-expanded")

            await tap(pending, in: window)
            XCTAssertTrue(window.containsAccessibilityElement(pendingStep))
            let outside = CGPoint(x: window.bounds.midX, y: window.bounds.height * 0.75)
            let tapped = await SyntheticFinger.tap(outside, in: window)
            XCTAssertTrue(tapped)
            let dismissed = await settles { !window.containsAccessibilityElement(self.pendingStep) }
            XCTAssertTrue(dismissed)

            await openPlan(in: window, step: step)
            _ = try await frame(of: pendingStep, in: window)
            let back = try await frame(of: "Chats", in: window)
            await tap(back, in: window)
            _ = try await frame(of: "Thread list", in: window)
        }
    }

    func testLongStepFitsBetweenBackAndNewChatInNarrowLayout() async throws {
        defer { AccessibilityAutomation.restore() }
        let longStep = String(repeating: "Check alignment across every device size. ", count: 5)
        let (window, _) = try showInWindow(
            ThreadPlanFixture(plan: makePlan(activeStep: longStep)),
            size: CGSize(width: 320, height: 700)
        )
        defer { window.isHidden = true }
        _ = try await assertToolbar(in: window, label: longStep)
        let back = try await frame(of: "Chats", in: window)
        await tap(back, in: window)
        _ = try await frame(of: "Thread list", in: window)
    }

    func testPlanStaysCollapsedWhenStepsReturnAfterAnEmptyUpdate() async throws {
        defer { AccessibilityAutomation.restore() }
        let plan = makePlan(activeStep: activeStep)
        let (window, host) = try showInWindow(ThreadPlanFixture(plan: plan))
        defer { window.isHidden = true }

        let step = try await frame(of: activeStep, in: window)
        await openPlan(in: window, step: step)
        _ = try await frame(of: pendingStep, in: window)

        var emptyPlan = plan
        emptyPlan.entries = []
        host.rootView = ThreadPlanFixture(plan: emptyPlan)
        let dismissed = await settles {
            !window.containsAccessibilityElement(self.pendingStep) && !window.containsAccessibilityElement(self.activeStep)
        }
        XCTAssertTrue(dismissed)

        host.rootView = ThreadPlanFixture(plan: plan)
        _ = try await frame(of: activeStep, in: window)
        let collapsed = try recognizedText(in: window)
        XCTAssertFalse(collapsed.contains(pendingStep), collapsed)
    }

    func testLongPlanScrollsWithinItsHeightLimit() async throws {
        defer { AccessibilityAutomation.restore() }
        var plan = makePlan(activeStep: activeStep)
        plan.entries += (1...20).map { PlanEntry(content: "Follow-up step \($0)", status: "pending") }
        let (window, _) = try showInWindow(ThreadPlanFixture(plan: plan))
        defer { window.isHidden = true }

        let step = try await frame(of: activeStep, in: window)
        await openPlan(in: window, step: step)
        _ = try await frame(of: pendingStep, in: window)
        let scroll = try XCTUnwrap(window.descendants(of: UIScrollView.self).first {
            $0.contentSize.height > $0.bounds.height + 100
        })
        XCTAssertEqual(scroll.bounds.height, 320, accuracy: 1)
        let bottom = CGRect(x: 0, y: scroll.contentSize.height - 1, width: 1, height: 1)
        scroll.scrollRectToVisible(bottom, animated: false)
        let text = try await recognizedText(in: window, showing: "Follow-up step 20")
        XCTAssertTrue(text.contains("Follow-up step 20"), text)
    }

    private func assertToolbar(in window: UIWindow, label: String) async throws -> CGRect {
        let step = try await frame(of: label, in: window)
        let back = try await frame(of: "Chats", in: window)
        let newChat = try await frame(of: "Start new chat", in: window)
        XCTAssertLessThanOrEqual(back.maxX, step.minX)
        XCTAssertLessThanOrEqual(step.maxX, newChat.minX)
        XCTAssertEqual(step.midY, back.midY, accuracy: 3)
        XCTAssertEqual(step.midY, newChat.midY, accuracy: 3)
        return step
    }

    private func frame(of label: String, in window: UIWindow) async throws -> CGRect {
        let frame = await window.accessibilityFrame(of: label)
        return try XCTUnwrap(frame, "Missing \(label)")
    }

    private func tap(_ frame: CGRect, in window: UIWindow) async {
        let point = window.convert(CGPoint(x: frame.midX, y: frame.midY), from: nil)
        let tapped = await SyntheticFinger.tap(point, in: window)
        XCTAssertTrue(tapped)
    }

    private func openPlan(in window: UIWindow, step: CGRect) async {
        if !(await window.activate(activeStep, within: .seconds(1))) {
            await tap(step, in: window)
        }
    }

    private func makePlan(activeStep: String) -> PlanSurface {
        PlanSurface(
            key: "progress:thread",
            title: "Progress",
            entries: [
                PlanEntry(content: "Review the chat and search layouts", status: "completed"),
                PlanEntry(content: "Align the composer and search heights", status: "completed"),
                PlanEntry(content: activeStep, status: "in_progress"),
                PlanEntry(content: pendingStep, status: "pending")
            ],
            awaitingApproval: false,
            approvalSessionID: nil,
            strikeCompleted: true
        )
    }
}

private struct ThreadPlanFixture: View {
    var plan: PlanSurface
    @State private var open = true
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Text("Thread list")
                .navigationTitle("Chats")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(isPresented: $open) {
                    thread
                        .modifier(ThreadPlanPresentation(plan: plan))
                        .navigationTitle("")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ThreadToolbar(onNewChat: {}) }
                }
        }
    }

    private var thread: some View {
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
