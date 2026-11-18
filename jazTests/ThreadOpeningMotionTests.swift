import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// How a thread's transcript arrives as it opens, read frame by frame from
/// the real chat view and stores against a stub backend.
@MainActor
final class ThreadOpeningMotionTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    private var defaults: UserDefaults!
    private var window: UIWindow?
    private var exchanges = 20

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            switch request.url?.path {
            case "/v1/sessions/\(threadID)/messages":
                return (200, Data(threadHistory(exchanges: exchanges).utf8))
            default:
                return (200, Data("{}".utf8))
            }
        }
        defaults = try XCTUnwrap(UserDefaults(suiteName: "ThreadOpeningMotionTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity(), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).thread.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
    }

    override func tearDown() async throws {
        streams?.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        sessions.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    /// A long thread's transcript is prepared off the main thread, so it
    /// arrives after the view: it fades in rather than popping in.
    func testPreparedTranscriptFadesIn() async throws {
        exchanges = 20
        let alphas = try await sampleLastAnswer(preload: false).map(\.alpha)
        XCTAssertLessThan(try XCTUnwrap(alphas.first), 0.3, "The transcript popped in: \(alphas)")
        XCTAssertGreaterThanOrEqual(alphas.filter { $0 > 0.05 && $0 < 0.95 }.count, 4, "The transcript popped in: \(alphas)")
        XCTAssertTrue(zip(alphas, alphas.dropFirst()).allSatisfy { $1 >= $0 - 0.01 }, "The transcript flickered: \(alphas)")
        XCTAssertGreaterThan(try XCTUnwrap(alphas.last), 0.99)
    }

    /// A short thread already loaded is drawn with the view, so it opens as
    /// it is, without an entrance of its own.
    func testTranscriptReadyOnOpenShowsAtOnce() async throws {
        exchanges = 3
        let samples = try await sampleLastAnswer(preload: true)
        let final = try XCTUnwrap(samples.last)
        XCTAssertTrue(samples.allSatisfy { $0.alpha > 0.99 && abs($0.y - final.y) <= 0.5 }, "The ready transcript animated: \(samples)")
    }

    /// The last answer's on-screen top edge and opacity, every frame from the
    /// chat view appearing until it has been still for a while.
    private func sampleLastAnswer(preload: Bool) async throws -> [TextFrames.Sample] {
        if preload {
            await sessions.loadThread(id: threadID)
        }
        let toasts = ToastStore()
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let frames = TextFrames(prefix: "Answer \(exchanges).")
        let shown = try showInWindow(
            ChatView(sessionID: threadID)
                .environment(connection!)
                .environment(sessions!)
                .environment(streams!)
                .environment(toasts)
                .environment(NavigationStore(defaults: defaults))
                .environment(AppPreferences(defaults: defaults))
                .environment(WorkspaceFileStore(connection: connection))
                .environment(SkillCatalogStore(connection: connection))
                .environment(ThreadContextStore(connection: connection)),
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        frames.start(in: shown.window)
        defer { frames.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if frames.samples.count > 30, frames.samples.suffix(30).allSatisfy({ $0 == frames.samples.last }) {
                break
            }
        }
        XCTAssertFalse(frames.samples.isEmpty, "The last answer never appeared")
        return frames.samples
    }
}

/// Samples a text view's presentation geometry on every display frame.
@MainActor
private final class TextFrames: NSObject {
    struct Sample: Equatable {
        var y: CGFloat
        var alpha: Float
    }

    private let prefix: String
    private var window: UIWindow?
    private var link: CADisplayLink?
    private(set) var samples: [Sample] = []

    init(prefix: String) {
        self.prefix = prefix
    }

    func start(in window: UIWindow) {
        self.window = window
        link = CADisplayLink(target: self, selector: #selector(sample))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func sample() {
        guard let window,
              let view = window.descendants(of: UITextView.self).first(where: { $0.attributedText.string.hasPrefix(prefix) })
        else { return }
        let layer = view.layer.presentation() ?? view.layer
        let windowLayer = window.layer.presentation() ?? window.layer
        var alpha: Float = 1
        var node: UIView? = view
        while let current = node {
            alpha *= (current.layer.presentation() ?? current.layer).opacity
            node = current.superview
        }
        samples.append(Sample(y: layer.convert(layer.bounds, to: windowLayer).minY, alpha: alpha))
    }
}

private let threadID = "thread-1"

private func threadHistory(exchanges: Int) -> String {
    let messages = (1...exchanges).flatMap { index -> [String] in
        let asked = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_792_310_400 + Double(index) * 60))
        let answered = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_792_310_430 + Double(index) * 60))
        return [
            #"{"seq":\#(index * 2 - 1),"role":"user","content":"Question \#(index). How is the press line doing?","blocks":[],"created_at":"\#(asked)"}"#,
            #"{"seq":\#(index * 2),"role":"assistant","content":"Answer \#(index). The press line ran its second shift and the scrap rate held steady.","blocks":[],"created_at":"\#(answered)"}"#
        ]
    }
    return """
    {"session":{"id":"\(threadID)","slug":"press-line","title":"Press line","status":"idle","runtime":"acp","created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z","last_attention_at":"2026-10-18T10:00:00Z"},
     "messages":[\(messages.joined(separator: ","))],"events":[],"latest_event_seq":0,
     "history_revision":1,"has_earlier":false,"before_event_seq":0,"before_message_seq":0}
    """
}
