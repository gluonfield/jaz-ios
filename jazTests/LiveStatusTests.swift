import XCTest
@testable import jaz

/// What desktop shows between a thread's last turn and its composer, state by
/// state, and the thread data that reaches it on the phone.
@MainActor
final class LiveStatusTests: XCTestCase {
    /// "Working" stands alone while the run is heard from. Only a run that
    /// looks stuck says how long it has been silent.
    func testOnlyAStuckRunSaysHowLongItHasBeenSilent() {
        XCTAssertEqual(SessionLiveness.detailText(for: .live(3), retrying: false), "")
        XCTAssertEqual(SessionLiveness.detailText(for: .quiet(75), retrying: false), "")
        XCTAssertEqual(SessionLiveness.detailText(for: .quiet(nil), retrying: false), "")
        XCTAssertEqual(SessionLiveness.detailText(for: .stale(600), retrying: false), "no updates for 10m")
        XCTAssertEqual(SessionLiveness.detailText(for: .stale(nil), retrying: false), "no recent updates")
        XCTAssertEqual(SessionLiveness.detailText(for: .stale(300), retrying: true), "")
        XCTAssertEqual(SessionLiveness.detailText(for: .idle, retrying: false), "")
    }

    func testStatusFollowsDesktopsPrecedence() {
        func label(compacting: Bool = false, stale: Bool = false, starting: Bool = false, thinking: Bool = false) -> String {
            SessionLiveness.label(agent: "claude", compacting: compacting, stale: stale, starting: starting, thinking: thinking)
        }
        XCTAssertEqual(label(), "Working")
        XCTAssertEqual(label(thinking: true), "Thinking")
        XCTAssertEqual(label(starting: true, thinking: true), "Starting Claude")
        XCTAssertEqual(label(stale: true, starting: true), "Claude is still marked running")
        XCTAssertEqual(label(compacting: true, thinking: true), "Compacting")
        XCTAssertEqual(label(compacting: true, stale: true), "Compaction is still marked running")
    }

    func testAgentsAreNamedAsOnDesktop() {
        XCTAssertEqual(AgentLabel.name("copilot"), "GitHub Copilot")
        XCTAssertEqual(AgentLabel.name("Kimi"), "Kimi")
        XCTAssertEqual(AgentLabel.name("claude-code"), "Claude Code")
        XCTAssertEqual(AgentLabel.name("local_helper"), "Local Helper")
        XCTAssertEqual(AgentLabel.name(" "), "Agent")
        XCTAssertEqual(AgentLabel.name(nil), "Agent")
    }

    /// A stuck run keeps its status, in red, rather than hiding it.
    func testAQuietOrStuckRunStillShowsItsStatus() {
        let stuck = ChatRunPolicy.resolve(
            locallyActive: false,
            sessionStatus: "running",
            isACP: true,
            acpState: "running",
            updatedAt: .now.addingTimeInterval(-600),
            lastActivityAt: nil
        )
        XCTAssertTrue(stuck.running)
        XCTAssertFalse(stuck.showsCurrentWork)
        let signal = SessionLiveness.signal(running: stuck.running, updatedAtDate: .now.addingTimeInterval(-600), lastActivityDate: nil)
        XCTAssertTrue(signal.isStale)
        XCTAssertEqual(SessionLiveness.detailText(for: signal, retrying: false), "no updates for 10m")
    }

    func testRetryStatusLastsWhileTheRunsLatestEnvelopeCarriesIt() throws {
        let retrying = try timeline(events: [
            acp(at: "08:00:01", type: "acp_tool", state: "running", fields: #""tool_calls":[{"id":"log","title":"Read scrap.log","kind":"read","status":"completed"}]"#),
            acp(at: "08:00:05", type: "acp", state: "running", fields: #""error":" Reconnecting... 2/5 ""#)
        ])
        XCTAssertEqual(retrying.retrying, "Reconnecting... 2/5")

        let progressed = try timeline(events: [
            acp(at: "08:00:05", type: "acp", state: "running", fields: #""error":"Reconnecting... 2/5""#),
            acp(at: "08:00:09", type: "acp_message", state: "running", fields: #""assistant":"Scrap held""#)
        ])
        XCTAssertNil(progressed.retrying)

        let failed = try timeline(events: [
            acp(at: "08:00:05", type: "acp", state: "failed", fields: #""error":"Provider failed""#)
        ])
        XCTAssertNil(failed.retrying)
    }

    func testTheLatestGoalEventSetsOrClearsTheThreadsGoal() throws {
        let recorded = ThreadGoal(objective: "Older goal", status: "active")
        let update = #"{"seq":1,"session_id":"session","type":"goal_update","at":"2026-11-21T08:00:01Z","goal":{"objective":"Cut scrap below 2%","status":"budgetLimited","token_budget":200000,"tokens_used":48210}}"#
        let clear = #"{"seq":2,"session_id":"session","type":"goal_clear","at":"2026-11-21T08:00:02Z"}"#

        let goal = try XCTUnwrap(timeline(events: [update]).activeGoal(recorded: recorded))
        XCTAssertEqual(goal.objective, "Cut scrap below 2%")
        XCTAssertEqual(goal.statusLabel, "Goal auto-continue limit reached")
        XCTAssertEqual(goal.tokenProgress?.used, 48210)
        XCTAssertEqual(goal.tokenProgress?.budget, 200000)

        XCTAssertNil(try timeline(events: [update, clear]).activeGoal(recorded: recorded))
        XCTAssertEqual(try timeline(events: []).activeGoal(recorded: recorded), recorded)
        XCTAssertNil(try timeline(events: []).activeGoal(recorded: ThreadGoal(objective: "Done", status: "complete")))
        XCTAssertNil(try timeline(events: []).activeGoal(recorded: ThreadGoal(objective: "Unknown")))
    }

    /// Desktop answers a plan asked as a permission from the dock's plan card,
    /// so that permission alone never hides the card.
    func testAPlanAskedAsAPermissionDoesNotBlockItsOwnDecision() throws {
        let plan = #"{"seq":1,"session_id":"session","type":"permission_request","at":"2026-11-21T08:00:01Z","permission":{"id":"plan-1","title":"Ready to code?","content":"1. Recalibrate the die","options":[{"id":"acceptEdits","name":"Yes","kind":"allow_always"},{"id":"plan","name":"No, keep planning","kind":"reject_once"}]}}"#
        let shell = #"{"seq":2,"session_id":"session","type":"permission_request","at":"2026-11-21T08:00:02Z","permission":{"id":"perm-1","title":"Run rm -rf build","options":[{"id":"allow","name":"Allow","kind":"allow_once"}]}}"#

        let waiting = try timeline(liveEvents: [plan])
        XCTAssertEqual(waiting.pendingPermissionIDs, ["plan-1"])
        XCTAssertTrue(waiting.blockingPermissionIDs.isEmpty)
        XCTAssertEqual(waiting.latestPlanDecision?.surface.approvalRequestID, "plan-1")

        XCTAssertEqual(try timeline(liveEvents: [plan, shell]).blockingPermissionIDs, ["perm-1"])
    }

    func testThreadRecordCarriesTheSteeredPromptAndGoal() throws {
        let session = try JSONDecoder().decode(JazSession.self, from: Data(#"""
        {"id":"session","slug":"session","status":"running","runtime":"acp","created_at":"2026-11-21T08:00:00Z","updated_at":"2026-11-21T08:00:00Z","last_attention_at":"2026-11-21T08:00:00Z",
         "pending_steer_message":{"id":"s1","text":"Also include yesterday","attachment_ids":["a1"]},
         "goal":{"id":"g1","objective":"Cut scrap below 2%","status":"active","tokens_used":12}}
        """#.utf8))
        XCTAssertEqual(session.pendingSteerMessage?.text, "Also include yesterday")
        XCTAssertEqual(session.pendingSteerMessage?.attachmentIDs, ["a1"])
        XCTAssertEqual(session.goal, ThreadGoal(objective: "Cut scrap below 2%", status: "active", tokensUsed: 12))
    }

    private func acp(at time: String, type: String, state: String, fields: String) -> String {
        #"{"session_id":"session","type":"\#(type)","at":"2026-11-21T\#(time)Z","acp":{"id":"session","slug":"session","agent":"claude","session_id":"native","state":"\#(state)",\#(fields)}}"#
    }

    private func timeline(events: [String] = [], liveEvents: [String] = []) throws -> TimelineBuild {
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [{"seq":1,"role":"user","content":"Summarise today's scrap","blocks":[],"created_at":"2026-11-21T08:00:00Z"}]
        """#.utf8))
        func decode(_ items: [String]) throws -> [SessionEvent] {
            try JSONDecoder().decode([SessionEvent].self, from: Data("[\(items.joined(separator: ","))]".utf8))
        }
        return TimelineBuilder.build(
            messages: messages,
            events: try decode(events),
            liveEvents: try decode(liveEvents),
            sessionID: "session"
        )
    }
}
