import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class ThreadPlanPresentationTests: XCTestCase {
    private let title = "Polish the thread layout"
    private let activeStep = "Verify the thread UI on iPhone"
    private let pendingStep = "Run the Release build"
    private let firstStep = "Review the chat and search layouts"
    private let secondStep = "Align the composer and search heights"
    private let thread = "plan-thread"

    private var transport: URLSession!
    private var services: AppServices!
    private var entries: [PlanEntry] = []
    private var includesLiveTool = false
    private var activityAge: TimeInterval = 0

    override func setUp() async throws {
        includesLiveTool = false
        activityAge = 0
        entries = [
            PlanEntry(content: firstStep, status: "completed"),
            PlanEntry(content: secondStep, status: "completed"),
            PlanEntry(content: activeStep, status: "in_progress"),
            PlanEntry(content: pendingStep, status: "pending")
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventStreamURLProtocol.self, StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ThreadPlanPresentationTests.\(UUID().uuidString)"))
        StubBackendURLProtocol.handler = { [unowned self] request in
            switch request.url?.path {
            case "/v1/threads/\(thread)/messages":
                return (200, try threadHistory())
            case "/v1/threads/\(thread)/queue":
                return (200, Data(ThreadWireFixture.queue().utf8))
            default:
                return (200, Data("{}".utf8))
            }
        }
        services = AppServices(defaults: defaults, session: transport)
        let error = await services.connection.connect(rawURL: "https://\(UUID().uuidString).open.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
    }

    override func tearDown() async throws {
        AccessibilityAutomation.restore()
        services.streams.clear()
        services.sessions.reset()
        services.connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testAnchoredPlanOpensAboveTheStatusAndBackStillWorks() async throws {
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let window = try await showThread(style: style)
            defer { window.isHidden = true }

            let status = try await frame(of: activeStep, in: window)
            let back = try await frame(of: "Chats", in: window)
            let newChat = try await frame(of: "Start new chat", in: window)
            XCTAssertGreaterThan(status.minY, newChat.maxY)
            XCTAssertFalse(window.containsAccessibilityElement("Working"))
            let collapsed = try recognizedText(in: window)
            let bar = try XCTUnwrap(window.descendants(of: UINavigationBar.self).first)
            let item = try XCTUnwrap(bar.topItem)
            XCTAssertTrue((item.title ?? "").isEmpty, "Open threads have no navigation title")
            XCTAssertFalse(collapsed.contains(title), collapsed)
            XCTAssertFalse(collapsed.contains(pendingStep), collapsed)
            attachPicture(of: window, named: "\(appearance)-collapsed")

            await tap(status, in: window)
            let first = try await frame(of: firstStep, in: window)
            let second = try await frame(of: secondStep, in: window)
            let pending = try await frame(of: pendingStep, in: window)
            XCTAssertLessThan(pending.maxY, status.minY)
            XCTAssertLessThan(status.minY - pending.maxY, 30)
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
            await tap(status, in: window)
            let dismissed = await settles { !window.containsAccessibilityElement(self.pendingStep) }
            XCTAssertTrue(dismissed)

            await tap(status, in: window)
            _ = try await frame(of: pendingStep, in: window)
            await tap(back, in: window)
            _ = try await frame(of: "Thread list", in: window)
        }
    }

    func testActivePlanRemainsAvailableDuringToolActivity() async throws {
        includesLiveTool = true
        let window = try await showThread()
        defer { window.isHidden = true }

        let tool = try await frame(of: "Capture simulator screenshots", in: window)
        let status = try await frame(of: activeStep, in: window)
        XCTAssertGreaterThan(status.midY, tool.midY)
        await tap(status, in: window)
        let pending = try await frame(of: pendingStep, in: window)
        XCTAssertLessThan(pending.maxY, status.minY)
    }

    func testStalePlanDoesNotAddAStatusBelowToolActivity() async throws {
        includesLiveTool = true
        activityAge = 600
        let window = try await showThread()
        defer { window.isHidden = true }

        _ = try await frame(of: "Capture simulator screenshots", in: window)
        XCTAssertFalse(window.containsAccessibilityElement(activeStep))
        let text = try recognizedText(in: window)
        XCTAssertFalse(text.contains("is still marked running"), text)
    }

    func testLongActiveStepLeavesTheToolbarUsableInNarrowLayout() async throws {
        let longStep = String(repeating: "Check alignment across screen sizes. ", count: 3).trimmingCharacters(in: .whitespaces)
        entries[2].content = longStep
        let window = try await showThread(size: CGSize(width: 320, height: 700))
        defer { window.isHidden = true }

        let status = try await frame(of: longStep, in: window)
        let back = try await frame(of: "Chats", in: window)
        let newChat = try await frame(of: "Start new chat", in: window)
        XCTAssertGreaterThan(status.minY, newChat.maxY)
        XCTAssertLessThanOrEqual(status.maxX, window.bounds.maxX)
        await tap(back, in: window)
        _ = try await frame(of: "Thread list", in: window)
    }

    func testPendingPlanKeepsWorkingAsTheTriggerAndRemovalClosesThePopover() async throws {
        entries[2].status = "completed"
        let window = try await showThread()
        defer { window.isHidden = true }

        let status = try await frame(of: "Working", in: window)
        await tap(status, in: window)
        _ = try await frame(of: pendingStep, in: window)

        let savedEntries = entries
        entries = []
        await services.sessions.loadThread(id: thread, force: true)
        let dismissed = await settles { !window.containsAccessibilityElement(self.pendingStep) }
        XCTAssertTrue(dismissed)

        entries = savedEntries
        await services.sessions.loadThread(id: thread, force: true)
        _ = try await frame(of: "Working", in: window)
        XCTAssertFalse(window.containsAccessibilityElement(pendingStep))
    }

    func testLongPlanScrollsWithinItsHeightLimit() async throws {
        entries += (1...20).map { PlanEntry(content: "Follow-up step \($0)", status: "pending") }
        let window = try await showThread()
        defer { window.isHidden = true }

        let status = try await frame(of: activeStep, in: window)
        await tap(status, in: window)
        _ = try await frame(of: pendingStep, in: window)
        let scroll = try XCTUnwrap(window.descendants(of: UIScrollView.self).first {
            $0.contentSize.height > $0.bounds.height + 100
        })
        XCTAssertEqual(scroll.bounds.height, 320, accuracy: 1)
        let bottom = CGRect(x: 0, y: scroll.contentSize.height - 1, width: 1, height: 1)
        scroll.scrollRectToVisible(bottom, animated: false)
        let reachedBottom = await settles { scroll.isAtBottom }
        XCTAssertTrue(reachedBottom, scroll.geometryDescription)
        let text = try recognizedText(in: window)
        XCTAssertTrue(text.contains("Follow-up step 20"), text)
    }

    private func showThread(style: UIUserInterfaceStyle = .light, size: CGSize? = nil) async throws -> UIWindow {
        let loaded = await services.sessions.loadThread(id: thread)
        XCTAssertTrue(loaded)
        let (window, _) = try showInWindow(
            ThreadPlanFixture(sessionID: thread)
                .environment(services: services)
                .environment(\.scenePhase, .active)
                .tint(JazTheme.primary)
                .font(JazFont.ui(15)),
            size: size
        )
        window.overrideUserInterfaceStyle = style
        window.makeKeyAndVisible()
        // Wait for the native push to settle before tapping using screen coordinates.
        try await Task.sleep(for: .milliseconds(500))
        return window
    }

    private func frame(of label: String, in window: UIWindow) async throws -> CGRect {
        let frame = await window.accessibilityFrame(of: label, within: .seconds(6))
        return try XCTUnwrap(frame, "Missing \(label)")
    }

    private func tap(_ frame: CGRect, in window: UIWindow) async {
        let point = window.convert(CGPoint(x: frame.midX, y: frame.midY), from: nil)
        let tapped = await SyntheticFinger.tap(point, in: window)
        XCTAssertTrue(tapped)
    }

    private func threadHistory() throws -> Data {
        let now = ISODate.format(Date.now.addingTimeInterval(-activityAge))
        let plan = PlanEvent(plan: entries)
        let planJSON = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        let toolEvent = includesLiveTool ? #"""
        ,{"seq":7,"session_id":"\#(thread)","type":"acp_tool","at":"\#(now)",
          "acp":{"id":"\#(thread)","slug":"\#(thread)","session_id":"\#(thread)","agent":"codex","state":"running",
            "tool_calls":[{"id":"capture","title":"Capture simulator screenshots","kind":"execute","status":"in_progress"}]}}
        """# : ""
        return Data(#"""
        {
          "session":{"id":"\#(thread)","slug":"\#(thread)","title":"\#(title)","status":"running","runtime":"acp",
            "created_at":"\#(now)","updated_at":"\#(now)","last_attention_at":"\#(now)"},
          "messages":[
            {"seq":1,"role":"user","content":"Polish the New Chat and thread layout.","blocks":[],"created_at":"\#(now)"},
            {"seq":2,"role":"assistant","content":"I’ll start with the navigation and composer. The search field and composer should sit at the same height so opening search feels like part of the same screen.\n\nThen I’ll check how the layout responds to a long title and a compact display.","blocks":[],"created_at":"\#(now)"},
            {"seq":3,"role":"user","content":"Keep Back visible, and leave the new-chat action where it is.","blocks":[],"created_at":"\#(now)"},
            {"seq":4,"role":"assistant","content":"The navigation bar keeps Back on the left and the thread actions on the right.\n\nI’ll check that a long step stays in the transcript column and that the composer remains accessible when the plan is open.","blocks":[],"created_at":"\#(now)"},
            {"seq":5,"role":"user","content":"Check light and dark mode too.","blocks":[],"created_at":"\#(now)"}
          ],
          "events":[{"seq":6,"session_id":"\#(thread)","type":"plan_update","at":"\#(now)","plan":\#(planJSON)}\#(toolEvent)],
          "history_revision":1,"latest_event_seq":\#(includesLiveTool ? 7 : 6),"acp_state":"running"
        }
        """#.utf8)
    }
}

private struct ThreadPlanFixture: View {
    let sessionID: String
    @State private var open = true

    var body: some View {
        NavigationStack {
            Text("Thread list")
                .navigationTitle("Chats")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(isPresented: $open) {
                    ChatView(sessionID: sessionID)
                }
        }
    }
}
