import Combine
import SwiftUI
import UIKit
@testable import jaz

let botChatBot = Bot(
    id: botChatID,
    kind: "bot",
    name: "Planner",
    avatar: BotAvatar(shape: .blob, color: .teal),
    unread: false,
    status: "idle",
    updatedAt: "2026-10-18T10:00:00Z"
)

let botChatID = "bot-1"

/// Pushes a bot's chat as the app's navigation does.
@MainActor
final class BotChatStack: ObservableObject {
    @Published var path: [String] = []
}

struct BotChatStackView: View {
    @ObservedObject var stack: BotChatStack

    var body: some View {
        NavigationStack(path: $stack.path) {
            Color.clear
                .navigationDestination(for: String.self) { id in
                    BotChatView(botID: id)
                }
        }
    }
}

struct BotHistoryHarness: View {
    @ObservedObject var state: TranscriptScrollState

    var body: some View {
        ScrollHarness(state: state) {
            BotChatLogView(
                bot: botChatBot,
                onOpenURL: { _ in }, onOpenFile: { _ in },
                onOpenRoutines: {},
                onStarter: { _ in },
                loadsHistoryOnScroll: !state.policy.isFollowing,
                onBrowseHistory: { state.policy.stopFollowing() }
            )
            .padding(.horizontal, 14)
        }
    }
}

/// One bot's history page, its messages ranging from one line to many
/// paragraphs, as real chats do. A page of no size holds nothing a person
/// sees, with everything still before it.
func botChatHistory(count: Int, before: Int? = nil, pageSize: Int? = nil, replies: [String]? = nil, starting: Date) throws -> String {
    let end = min(count, (before ?? (count + 1)) - 1)
    let start = max(1, end - (pageSize ?? count) + 1)
    let events = try (start..<end + 1).map { seq in
        let sentence = "The press line ran its second shift and the scrap rate held steady. "
        let text = replies?[seq - 1] ?? "Update \(seq). " + String(repeating: sentence, count: seq.isMultiple(of: 5) ? 40 : 1 + seq % 2)
        let encodedText = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        let at = ISO8601DateFormatter().string(from: starting.addingTimeInterval(Double(seq) * 30))
        return #"{"seq":\#(seq),"session_id":"\#(botChatID)","type":"room_message","at":"\#(at)","room_message":{"speaker":"bot","bot_id":"\#(botChatID)","name":"Planner","text":\#(encodedText)}}"#
    }
    return """
    {"session":{"id":"\(botChatID)","slug":"planner","title":"Planner","status":"idle","runtime":"acp","source_type":"bot","created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z","last_attention_at":"2026-10-18T10:00:00Z"},
     "messages":[],"events":[\(events.joined(separator: ","))],"latest_event_seq":\(count),
     "history_revision":7,"has_earlier":\(start > 1),"oldest_seq":\(start),"replay_cursor":\(end),"server_head_seq":\(count)}
    """
}

/// Samples native presentation geometry rather than only the final SwiftUI state.
@MainActor
final class ChatBubbleFrames: NSObject {
    struct Sample: Codable {
        var time: TimeInterval
        var y: CGFloat
        var height: CGFloat
        var reduceMotion: Bool
        var opacity: Float
    }

    private let window: UIWindow
    private let text: String
    private var link: CADisplayLink?
    private var startTime: TimeInterval = 0
    private var images: [UIImage] = []
    private(set) var samples: [Sample] = []

    init(window: UIWindow, text: String) {
        self.window = window
        self.text = text
    }

    func start() {
        startTime = CACurrentMediaTime()
        link = CADisplayLink(target: self, selector: #selector(sample))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func sample() {
        guard let view = window.descendants(of: UITextView.self).first(where: { $0.attributedText.string == text }) else {
            return
        }
        let layer = view.layer.presentation() ?? view.layer
        let frame = layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
        let opacity = sequence(first: layer, next: \.superlayer).reduce(Float(1)) { $0 * $1.opacity }
        samples.append(Sample(time: CACurrentMediaTime() - startTime, y: frame.minY, height: frame.height, reduceMotion: UIAccessibility.isReduceMotionEnabled, opacity: opacity))
        if ProcessInfo.processInfo.environment["JAZ_SEND_MOTION_OUTPUT"] != nil {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            images.append(UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            })
        }
    }

    func save(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(samples).write(to: directory.appending(path: "frames.json"))
        for (index, image) in images.enumerated() {
            try image.pngData()?.write(to: directory.appending(path: "frame-\(index).png"))
        }
    }
}
