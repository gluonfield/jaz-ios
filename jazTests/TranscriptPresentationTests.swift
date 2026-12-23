import UIKit
import XCTest
@testable import jaz

final class TranscriptPresentationTests: XCTestCase {
    func testOnlyAdditionalWebCitationsNeedASourceMenu() {
        let a = ProjectedCitation(url: "https://example.com/a")
        let b = ProjectedCitation(url: "https://example.com/b")
        let text = "[A](https://example.com/a)"
        XCTAssertEqual(ProjectedCitation.additionalSources([a, a], markdown: "No links"), [a])
        XCTAssertTrue(ProjectedCitation.additionalSources([a], markdown: text).isEmpty)
        XCTAssertEqual(ProjectedCitation.additionalSources([a, b, b], markdown: text), [b])
    }

    func testLiveSectionTracksParallelToolsAndIgnoresFinishedCalls() throws {
        func tool(_ id: String, _ status: String) throws -> TimelineItem {
            let data = Data("{\"id\":\"\(id)\",\"status\":\"\(status)\"}".utf8)
            let call = try JSONDecoder().decode(ACPToolCall.self, from: data)
            return .tools([call], key: id, at: "2026-09-28T08:00:02Z")
        }
        let a = try tool("a", "running")
        let b = try tool("b", "in_progress")
        let turn = TimelineTurn(index: 1, opener: nil, items: [a, b, try tool("c", "completed")])
        let live = TranscriptTurnSections.liveTurn(for: turn)
        XCTAssertEqual(live.sections.count, 1)
        let activity = try XCTUnwrap(live.activity)
        XCTAssertEqual(activity.activeIDs, Set([a.id, b.id]))
        XCTAssertEqual(activity.current?.id, "b")
    }

    func testLiveThoughtAndToolShareOneDisclosureBeforeAnswer() throws {
        let timeline = try timelineFixture()
        let turn = try XCTUnwrap(timeline.turns.last)
        let sections = TranscriptTurnSections.activeSections(for: turn)

        XCTAssertEqual(sections.map(TranscriptRhythm.isActivityRow), [false, true, false])
        guard sections.count == 3, case let .work(items, _, key) = sections[1] else {
            return XCTFail("Expected one live disclosure")
        }
        XCTAssertEqual(items.map(\.id), turn.items.prefix(2).map(\.id))
        XCTAssertEqual(key, "work:\(turn.id)")
        XCTAssertEqual(TranscriptRhythm.gaps(for: sections), [
            0,
            TranscriptRhythm.rowToBlockGap,
            TranscriptRhythm.rowToBlockGap,
        ])
    }

    func testFoldedWorkIsOneActivityRowBeforeTheAnswer() throws {
        let timeline = try timelineFixture()
        let turn = try XCTUnwrap(timeline.turns.last)
        let sections = TranscriptTurnSections.inactiveSections(for: turn, timeline: timeline)

        XCTAssertEqual(sections.map(TranscriptRhythm.isActivityRow), [false, true, false])
    }

    func testAdjacentBlocksKeepTheWiderGap() {
        XCTAssertEqual(TranscriptRhythm.gap(before: false, after: false), TranscriptRhythm.blockGap)
        XCTAssertEqual(TranscriptRhythm.gap(before: false, after: nil), 0)
    }

    func testAttachmentImagesAreRecognisedByTypeOrExtension() {
        XCTAssertTrue(TranscriptImageKind.isImage(name: "image-078CFD85.jpeg", mimeType: nil))
        XCTAssertTrue(TranscriptImageKind.isImage(name: "scan", mimeType: "image/heic"))
        XCTAssertTrue(TranscriptImageKind.isImage(name: "PHOTO.PNG", mimeType: "application/octet-stream"))
        XCTAssertFalse(TranscriptImageKind.isImage(name: "manual.pdf", mimeType: "application/pdf"))
        XCTAssertFalse(TranscriptImageKind.isImage(name: "diagram.svg", mimeType: "image/svg+xml"))
        XCTAssertFalse(TranscriptImageKind.isImage(name: "diagram.svg", mimeType: nil))
    }

    func testUngroupedTranscriptStartsEachUserTurnWithTheTurnGap() throws {
        let timeline = try timelineFixture()
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [{"seq":9,"role":"user","content":"Now the camera","blocks":[],"created_at":"2026-09-28T08:01:00Z"}]
        """#.utf8))
        let items = timeline.items + messages.map(TimelineItem.message)

        XCTAssertEqual(TranscriptRhythm.flatGaps(for: items), [
            0,
            TranscriptRhythm.rowToBlockGap,
            0,
            TranscriptRhythm.rowToBlockGap,
            TranscriptRhythm.turnGap,
        ])
    }

    func testSavedAttachmentBlockKeepsItsServerIdentity() throws {
        let block = try JSONDecoder().decode(MessageBlock.self, from: Data(#"""
        {"type":"attachment","id":"df5f24c4","name":"image-078CFD85.jpeg","mime_type":"image/jpeg","size":3686291}
        """#.utf8))
        let item = MessageAttachmentItem(block: block)

        XCTAssertEqual(item.id, "df5f24c4")
        XCTAssertTrue(item.isImage)
        XCTAssertEqual(item.detail, "3.5 MB")
    }

    func testDownsamplingBoundsLargePhotos() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 3_000, height: 2_000), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }())
        let data = try XCTUnwrap(renderer.jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3_000, height: 2_000))
        })

        let image = try XCTUnwrap(TranscriptImageStore.downsample(data, maxPixelSize: TranscriptImageTier.thumbnail.rawValue))

        XCTAssertEqual(max(image.size.width, image.size.height), CGFloat(TranscriptImageTier.thumbnail.rawValue))
        XCTAssertEqual(image.size.width / image.size.height, 1.5, accuracy: 0.01)
    }

    func testSeededUploadIsServedWithoutARepository() async throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
        let data = try XCTUnwrap(renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        })
        let store = TranscriptImageStore()
        store.seedUpload(
            AttachmentUpload(name: "image-1.png", mimeType: "image/png", size: data.count, data: data),
            as: "uploaded-id",
            sessionID: "session"
        )

        let image = await store.image(
            for: .attachment(sessionID: "session", attachmentID: "uploaded-id"),
            tier: .thumbnail,
            repository: nil
        )

        XCTAssertNotNil(image)
    }

    private func timelineFixture() throws -> TimelineBuild {
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [{"seq":1,"role":"user","content":"Wire the arm","blocks":[],"created_at":"2026-09-28T08:00:00Z"}]
        """#.utf8))
        let events = try JSONDecoder().decode([SessionEvent].self, from: Data(#"""
        [
          {"seq":2,"session_id":"session","type":"acp_thought","at":"2026-09-28T08:00:01Z",
           "acp":{"id":"session","slug":"session","agent":"codex","session_id":"native","state":"running","thought":"**Reading the manual**"}},
          {"seq":4,"session_id":"session","type":"acp_tool","at":"2026-09-28T08:00:02Z",
           "acp":{"id":"session","slug":"session","agent":"codex","session_id":"native","state":"running",
                  "tool_calls":[{"id":"read-manual","title":"Read manual.pdf","kind":"read","status":"completed"}]}},
          {"seq":6,"session_id":"session","type":"acp_message","at":"2026-09-28T08:00:03Z","content":"Plug the 12 V adapter into POWER.",
           "acp":{"id":"session","slug":"session","agent":"codex","session_id":"native","state":"running","assistant":"Plug the 12 V adapter into POWER."}}
        ]
        """#.utf8))
        return TimelineBuilder.build(messages: messages, events: events, sessionID: "session")
    }
}
