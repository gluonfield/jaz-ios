import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class LiveVoicePresentationTests: XCTestCase {
    func testInputAndPlaybackStateStaySeparateAndReset() async {
        let session = LiveVoiceSession(client: APIClient(baseURL: "https://voice.invalid", token: ""), sessionID: UUID().uuidString)
        defer { session.dispose() }
        session.receive(["type": "state", "value": ["phase": "listening"]])
        session.receive(["type": "level", "input": 0.0, "output": 0.8, "inputActive": false, "outputActive": true])
        XCTAssertEqual(session.inputLevel, 0)
        XCTAssertFalse(session.inputActive)
        XCTAssertTrue(session.outputActive)
        session.receive(["type": "state", "value": ["phase": "listening", "speakerMuted": true, "muted": true]])
        session.receive(["type": "level", "input": 0.8, "output": 0.8, "inputActive": true, "outputActive": true])
        XCTAssertEqual(session.inputLevel, 0)
        XCTAssertEqual(session.outputLevel, 0)
        XCTAssertFalse(session.inputActive)
        XCTAssertFalse(session.outputActive)
        session.receive(["type": "state", "value": ["phase": "off"]])
        XCTAssertEqual(session.inputLevel, 0)
        XCTAssertEqual(session.outputLevel, 0)
    }

    func testMicrophoneStatusPrioritizesConnectionMuteAndRealInput() {
        func title(_ phase: LiveVoiceSession.Phase = .listening, muted: Bool = false, active: Bool = false, recognizing: Bool = false) -> String {
            LiveVoiceMicrophoneStatus(phase: phase, muted: muted, inputActive: active, inputLevel: 0, recognizing: recognizing).title
        }
        XCTAssertEqual(title(), "Listening")
        XCTAssertEqual(title(active: true, recognizing: true), "Hearing you")
        XCTAssertEqual(title(recognizing: true), "Recognizing your words…")
        XCTAssertEqual(title(muted: true, active: true), "Microphone off")
        XCTAssertEqual(title(.error, active: true), "Voice disconnected")
    }

    func testCaptionsRemainScrollableOnSmallScreenAndLargeType() async throws {
        for size in [CGSize(width: 320, height: 568), CGSize(width: 852, height: 393)] {
            let messages = (0..<14).map { index in
                LiveVoiceMessage(id: "\(index)", callID: "fixture", role: index.isMultiple(of: 2) ? "user" : "assistant", text: "Реплика \(index). Проверяем, что длинная транскрипция моих слов остаётся читаемой и доступной при большом размере шрифта.", at: "2026-11-09T12:00:00Z")
            }
            let root = VStack(spacing: 0) {
                LiveVoiceCaptions(messages: messages, finalized: Set(messages.dropLast().map(\.id)), assistantName: "Jaz")
                LiveVoiceMicrophoneStatus(phase: .listening, muted: false, inputActive: true, inputLevel: 0.6, recognizing: true)
            }
            .background(.black).foregroundStyle(.white).environment(\.dynamicTypeSize, .accessibility1)
            let (window, host) = try showInWindow(root, size: size)
            defer { window.isHidden = true }
            let settled = await layoutSettles(host.view) {
                host.view.descendants(of: UIScrollView.self).contains { $0.contentSize.height > $0.bounds.height && $0.bounds.height > 100 }
            }
            XCTAssertTrue(settled)
            let scroll = try XCTUnwrap(host.view.descendants(of: UIScrollView.self).first)
            XCTAssertLessThanOrEqual(scroll.bounds.width, size.width)
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        }
    }

    func testStreamingCaptionsKeepLatestWordsVisible() async throws {
        var messages = (0..<10).map { index in
            LiveVoiceMessage(id: "\(index)", callID: "fixture", role: "user", text: "A longer spoken phrase that wraps onto several lines in the transcript.", at: "2026-11-09T12:00:00Z")
        }
        let (window, host) = try showInWindow(LiveVoiceCaptions(messages: messages, finalized: [], assistantName: "Jaz"), size: CGSize(width: 393, height: 400))
        defer { window.isHidden = true }
        let initial = await layoutSettles(host.view) {
            host.view.descendants(of: UIScrollView.self).contains { $0.contentSize.height > 400 && $0.isAtBottom }
        }
        XCTAssertTrue(initial)
        let scroll = try XCTUnwrap(host.view.descendants(of: UIScrollView.self).first)
        let oldHeight = scroll.contentSize.height
        messages[9].text += String(repeating: " More words are arriving while I speak.", count: 12)
        host.rootView = LiveVoiceCaptions(messages: messages, finalized: [], assistantName: "Jaz")
        let followed = await layoutSettles(host.view) { scroll.contentSize.height > oldHeight && scroll.isAtBottom }
        XCTAssertTrue(followed, scroll.geometryDescription)
    }

    func testVoiceScreenPreview() async throws {
        let messages = [
            LiveVoiceMessage(id: "1", callID: "fixture", role: "user", text: "Помоги мне спланировать завтрашний день. Утром хочу пробежаться, а вечером закончить проект.", at: "2026-11-09T12:00:00Z"),
            LiveVoiceMessage(id: "2", callID: "fixture", role: "assistant", text: "Давай начнём с утра. Во сколько тебе удобно выйти на пробежку?", at: "2026-11-09T12:00:01Z"),
            LiveVoiceMessage(id: "3", callID: "fixture", role: "user", text: "Думаю, около десяти. И ещё нужно оставить время", at: "2026-11-09T12:00:02Z"),
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoicePresentationURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        let session = LiveVoiceSession(client: APIClient(baseURL: "https://voice.invalid", token: "", session: transport), sessionID: UUID().uuidString)
        defer {
            session.dispose()
            transport.invalidateAndCancel()
        }
        session.receive(["type": "state", "value": ["phase": "listening"]])
        for message in messages {
            let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(message))
            session.receive(["type": "transcript", "value": value, "final": message.id != "3"])
        }
        XCTAssertEqual(session.messages.map(\.text), messages.map(\.text))
        XCTAssertEqual(session.finalizedTranscripts, ["1", "2"])
        session.receive(["type": "level", "input": 0.65, "output": 0.0, "inputActive": true, "outputActive": false])
        let root = LiveVoiceScreen(voice: session, onExit: {}).preferredColorScheme(.dark)
        let (window, host) = try showInWindow(AnyView(root), size: CGSize(width: 430, height: 932))
        defer { window.isHidden = true }
        let settled = await layoutSettles(host.view) { host.view.bounds.height > 0 }
        XCTAssertTrue(settled)
        let renderer = UIGraphicsImageRenderer(bounds: host.view.bounds)
        let image = renderer.image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Voice transcript preview"
        attachment.lifetime = .keepAlways
        add(attachment)
        var final = messages[2]
        final.text += " для отдыха."
        let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(final))
        session.receive(["type": "transcript", "value": value, "final": true])
        XCTAssertEqual(session.messages.count, 3)
        XCTAssertEqual(session.messages.last?.text, final.text)
        XCTAssertTrue(session.finalizedTranscripts.contains("3"))
        session.receive(["type": "state", "value": ["phase": "connecting"]])
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertTrue(session.finalizedTranscripts.isEmpty)
        host.rootView = AnyView(EmptyView())
        _ = await layoutSettles(host.view) { host.view.descendants(of: UIScrollView.self).isEmpty }
        withExtendedLifetime(session) {}
    }
}

private final class VoicePresentationURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
