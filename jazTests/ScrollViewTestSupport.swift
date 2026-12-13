import SwiftUI
import UIKit
import Vision
import WebKit
import XCTest
@testable import jaz

/// A view shown in its own window on the test host's scene.
@MainActor
func showInWindow<Root: View>(_ root: Root, size: CGSize) throws -> (window: UIWindow, host: UIHostingController<Root>) {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let host = UIHostingController(rootView: root)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: size)
    window.rootViewController = host
    window.isHidden = false
    return (window, host)
}

/// The real chat view for a thread, with the stores it reads.
@MainActor
func chatView(
    sessionID: String,
    connection: ConnectionStore,
    sessions: SessionStore,
    streams: StreamCoordinator,
    toasts: ToastStore,
    defaults: UserDefaults
) -> some View {
    ChatView(sessionID: sessionID)
        .environment(connection)
        .environment(sessions)
        .environment(sessions.uploads)
        .environment(streams)
        .environment(toasts)
        .environment(NavigationStore(defaults: defaults))
        .environment(AppPreferences(defaults: defaults))
        .environment(WorkspaceFileStore(connection: connection))
        .environment(SkillCatalogStore(connection: connection))
        .environment(ThreadContextStore(connection: connection))
}

/// Lays a hosted view out until a condition has held for 100 ms of passes.
@MainActor
func layoutSettles(
    _ view: UIView,
    within timeout: Duration = .seconds(3),
    until condition: @MainActor () -> Bool
) async -> Bool {
    await settles(within: timeout) {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        return condition()
    }
}

/// Waits until a condition has held for 100 ms, leaving the views to lay
/// themselves out.
@MainActor
func settles(
    within timeout: Duration = .seconds(3),
    until condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var matchedSince: ContinuousClock.Instant?
    while ContinuousClock.now < deadline {
        if condition() {
            let since = matchedSince ?? .now
            matchedSince = since
            if since.duration(to: .now) >= .milliseconds(100) {
                return true
            }
        } else {
            matchedSince = nil
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

/// The words a window shows, read off its picture: SwiftUI draws its own
/// text, so no label holds it.
@MainActor
func recognizedText(in window: UIWindow, recognitionLanguages: [String]? = nil) throws -> String {
    let image = window.picture()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    if let recognitionLanguages { request.recognitionLanguages = recognitionLanguages }
    try VNImageRequestHandler(cgImage: try XCTUnwrap(image.cgImage)).perform([request])
    return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
}

/// The words a window shows, once it shows the words waited for or the wait
/// is over.
@MainActor
func recognizedText(in window: UIWindow, showing expected: String) async throws -> String {
    var words = ""
    for _ in 0..<40 where !words.contains(expected) {
        try await Task.sleep(for: .milliseconds(250))
        words = try recognizedText(in: window)
    }
    return words
}

extension UIWindow {
    /// A picture of everything the window draws.
    func picture() -> UIImage {
        UIGraphicsImageRenderer(bounds: bounds).image { _ in
            drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
    }
}

extension UIImage {
    /// How much more red than green the picture holds at a point, of 255:
    /// none in a neutral background, most in a red fill.
    func redness(at point: CGPoint) throws -> Int {
        let patch = CGRect(x: point.x * scale, y: point.y * scale, width: 10, height: 10)
        let cropped = try XCTUnwrap(cgImage?.cropping(to: patch))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel[0]) - Int(pixel[1])
    }
}

extension XCTestCase {
    /// Keeps a picture of the window with the test's results.
    @MainActor
    func attachPicture(of window: UIWindow?, named name: String) {
        guard let window else { return }
        let attachment = XCTAttachment(image: window.picture())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension UIWindow {
    /// The system symbols of the navigation bar's trailing buttons.
    var trailingBarSymbols: [String] {
        descendants(of: UINavigationBar.self)
            .flatMap { $0.items ?? [] }
            .flatMap { $0.trailingItemGroups.flatMap(\.barButtonItems) }
            .compactMap { item in
                let description = item.image?.description ?? ""
                guard let range = description.range(of: "symbol(system: ") else { return nil }
                return String(description[range.upperBound...].prefix { $0 != ")" })
            }
    }
}

extension WKWebView {
    /// Waits until a script's value, as text, is the expected one.
    @MainActor
    func value(of script: String, becomes expected: String, file: StaticString = #filePath, line: UInt = #line) async -> Bool {
        var last = ""
        for _ in 0..<200 {
            last = ((try? await evaluateJavaScript("String(\(script))")) as? String) ?? ""
            if last == expected { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Expected \"\(expected)\", the page gives \"\(last)\"", file: file, line: line)
        return false
    }

    /// Waits for the page's words, however its paragraphs break them.
    @MainActor
    func reads(_ expected: String, file: StaticString = #filePath, line: UInt = #line) async -> Bool {
        await value(
            of: "(document.body?.innerText ?? '').split(/\\n/).map((part) => part.trim()).filter(Boolean).join(' ')",
            becomes: expected,
            file: file,
            line: line
        )
    }
}

extension UIView {
    func descendants<ViewType: UIView>(of type: ViewType.Type) -> [ViewType] {
        subviews.flatMap { child in
            ((child as? ViewType).map { [$0] } ?? []) + child.descendants(of: type)
        }
    }
}

extension UIScrollView {
    var bottomOffset: CGFloat {
        max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    var isAtBottom: Bool {
        abs(contentOffset.y - bottomOffset) <= 2
    }

    var geometryDescription: String {
        "offset=\(contentOffset.y), content=\(contentSize.height), viewport=\(bounds.height), insets=\(adjustedContentInset)"
    }
}

/// The scroll state a hosted transcript test drives: whether the transcript
/// follows, where it scrolls to, and how tall its viewport is (the keyboard
/// shrinks it).
@MainActor
class TranscriptScrollState: ObservableObject {
    @Published var policy = TranscriptScrollPolicy()
    @Published var position = ScrollPosition(idType: String.self)
    @Published var isNearBottom = true
    @Published var viewportHeight: CGFloat = 600
}

/// The real transcript scroll container around a test's content, as tall as
/// the state's viewport.
struct ScrollHarness<Content: View>: View {
    @ObservedObject var state: TranscriptScrollState
    @ViewBuilder var content: Content

    var body: some View {
        TranscriptScrollContainer(
            position: $state.position,
            isNearBottom: $state.isNearBottom,
            sizeChangeAnchor: state.policy.sizeChangeAnchor,
            onUserInteraction: { state.policy.stopFollowing() },
            onTap: {}
        ) {
            content
        }
        .frame(height: state.viewportHeight, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Samples the text view that draws some text on every display frame: which
/// view it is, where it sits in the window and how opaque it is drawn.
@MainActor
final class TextViewFrames: NSObject {
    struct Sample: Equatable {
        var view: ObjectIdentifier
        var y: CGFloat
        var alpha: Float
    }

    private let window: UIWindow
    private let matches: (String) -> Bool
    private var link: CADisplayLink?
    private(set) var samples: [Sample] = []
    /// Frames in which no text view drew the text.
    private(set) var missed = 0

    init(in window: UIWindow, where matches: @escaping (String) -> Bool) {
        self.window = window
        self.matches = matches
    }

    /// Takes the frame on screen now, then every frame after it.
    func start() {
        sample()
        link = CADisplayLink(target: self, selector: #selector(sample))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func sample() {
        guard let view = window.descendants(of: UITextView.self).first(where: { matches($0.attributedText.string) }) else {
            missed += 1
            return
        }
        var alpha: Float = 1
        var node: UIView? = view
        while let current = node {
            alpha *= (current.layer.presentation() ?? current.layer).opacity
            node = current.superview
        }
        samples.append(Sample(
            view: ObjectIdentifier(view),
            y: view.frameDrawn(in: window).minY,
            alpha: alpha
        ))
    }
}

/// Samples a lifted message on every display frame its copy is drawn in:
/// how the copy over the chat compares with the message in its row.
@MainActor
final class LiftedMessageFrames: NSObject {
    struct Sample {
        /// How far the copy's words lie from the same words in the row.
        var offset: CGFloat = 0
        /// How far their size is from the row's.
        var resize: CGFloat = 0
        /// How far the copy is drawn past the part of the transcript that
        /// shows messages, over the bars above and below it.
        var overdraw: CGFloat = 0
    }

    private let window: UIWindow
    private let text: String
    private var link: CADisplayLink?
    private(set) var samples: [Sample] = []
    /// Frames in which the copy drew none of the message's words.
    private(set) var missed = 0

    init(in window: UIWindow, drawing text: String) {
        self.window = window
        self.text = text
    }

    func start() {
        link = CADisplayLink(target: self, selector: #selector(sample))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func sample() {
        guard let cover = window.rootViewController?.presentedViewController?.view else { return }
        // A long message is drawn in pieces, each by a text view of its own.
        let words = window.descendants(of: UITextView.self).filter { !$0.text.isEmpty && text.contains($0.text) }
        let pairs = words.filter { $0.isDescendant(of: cover) }.compactMap { copy in
            words.first { !$0.isDescendant(of: cover) && $0.text == copy.text }.map { (copy, $0) }
        }
        guard !pairs.isEmpty, let transcript = pairs[0].1.enclosingTranscript else {
            missed += 1
            return
        }
        let shows = transcript.convert(transcript.bounds.inset(by: transcript.adjustedContentInset), to: window)
        var sample = Sample()
        for (copy, row) in pairs {
            let drawn = copy.frameDrawn(in: window)
            let home = row.frameDrawn(in: window)
            sample.offset = max(sample.offset, abs(drawn.minX - home.minX), abs(drawn.minY - home.minY))
            sample.resize = max(sample.resize, abs(drawn.width - home.width), abs(drawn.height - home.height))
            // A piece of a long message may be cut away altogether.
            let seen = copy.partDrawn(in: window)
            if !seen.isNull {
                sample.overdraw = max(sample.overdraw, shows.minY - seen.minY, seen.maxY - shows.maxY)
            }
        }
        samples.append(sample)
    }
}

extension UIView {
    /// Where the view is drawn in its window in the frame on screen.
    func frameDrawn(in window: UIWindow) -> CGRect {
        layer.frameDrawn(in: window)
    }

    /// The part of the view the layers around it leave to be seen.
    func partDrawn(in window: UIWindow) -> CGRect {
        sequence(first: layer, next: \.superlayer)
            .prefix { $0 !== window.layer }
            .filter { $0.masksToBounds || $0.mask != nil }
            .reduce(frameDrawn(in: window)) { $0.intersection($1.frameDrawn(in: window)) }
    }

    /// The scroll view a message's text view sits in, past the text view itself.
    var enclosingTranscript: UIScrollView? {
        superview?.enclosingScrollView
    }
}

private extension CALayer {
    func frameDrawn(in window: UIWindow) -> CGRect {
        let drawn = presentation() ?? self
        return drawn.convert(drawn.bounds, to: window.layer.presentation() ?? window.layer)
    }
}
