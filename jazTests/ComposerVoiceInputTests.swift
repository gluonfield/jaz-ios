import XCTest
@testable import jaz

@MainActor
final class ComposerVoiceInputTests: XCTestCase {
    func testPrimaryActionBecomesVoiceOnlyForAnEmptyIdleDraft() {
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: false, voiceAvailable: true), .voice)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: true, voiceAvailable: true), .send)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: true, hasContent: false, voiceAvailable: true), .stop)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: true, hasContent: true, voiceAvailable: true), .send)
        XCTAssertEqual(ComposerPrimaryAction.resolve(running: false, hasContent: false, voiceAvailable: false), .send)
    }

    func testDictatedTextJoinsTheDraftWithNaturalSpacing() {
        for (draft, transcript, expected) in [
            ("", " Hello there ", "Hello there"),
            ("Hello", "there", "Hello there"),
            ("Hello ", "there", "Hello there"),
            ("(", "note", "(note"),
            ("Hello", ", there", "Hello, there"),
            ("Hello", "   ", "Hello"),
        ] {
            XCTAssertEqual(ComposerDictation.inserting(transcript, into: draft), expected)
        }
    }

    func testVoiceChatShowsThreadTurnsWithoutEmptyOrSystemMessages() {
        let lines = LiveVoiceChatLine.history(
            messages: [
                ChatMessage(seq: 1, role: "system", content: "Hidden", blocks: [], createdAt: "2026-11-09T09:00:00Z"),
                ChatMessage(seq: 2, role: "user", content: "Status?", blocks: [], createdAt: "2026-11-09T09:00:01Z"),
                ChatMessage(seq: 3, role: "assistant", content: "  ", blocks: [], createdAt: "2026-11-09T09:00:02Z"),
                ChatMessage(seq: 4, role: "assistant", content: "On track.", blocks: [], createdAt: "2026-11-09T09:00:03Z"),
            ],
            events: [],
            isBot: false
        )
        XCTAssertEqual(lines.map(\.text), ["Status?", "On track."])
        XCTAssertEqual(lines.map(\.isUser), [true, false])
    }

    func testVoiceChatKeepsABotsPrivateTextOutOfTheLog() {
        let lines = LiveVoiceChatLine.history(
            messages: [
                ChatMessage(seq: 1, role: "user", content: "Morning", blocks: [], createdAt: "2026-11-09T09:00:00Z"),
                ChatMessage(seq: 2, role: "assistant", content: "Private scratchpad", blocks: [], createdAt: "2026-11-09T09:00:05Z"),
            ],
            events: [],
            isBot: true
        )
        XCTAssertFalse(lines.contains { $0.text == "Private scratchpad" })
    }
}
