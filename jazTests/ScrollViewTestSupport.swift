import SwiftUI
import UIKit
import Vision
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
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var matchedSince: ContinuousClock.Instant?
    while ContinuousClock.now < deadline {
        view.setNeedsLayout()
        view.layoutIfNeeded()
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
func recognizedText(in window: UIWindow) throws -> String {
    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: try XCTUnwrap(image.cgImage)).perform([request])
    return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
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
    @Published var viewportHeight: CGFloat = 600
}

/// The real transcript scroll container around a test's content, as tall as
/// the state's viewport.
struct ScrollHarness<Content: View>: View {
    @ObservedObject var state: TranscriptScrollState
    @ViewBuilder var content: Content

    @State private var isNearBottom = true

    var body: some View {
        TranscriptScrollContainer(
            position: $state.position,
            isNearBottom: $isNearBottom,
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
