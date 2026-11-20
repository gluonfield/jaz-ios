import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// A tool line that sweeps in ends exactly as the same line shown still: the
/// sweep leaves nothing over or around it that changes its colour.
@MainActor
final class ToolActivitySweepTests: XCTestCase {
    private final class Line: ObservableObject {
        @Published var calls: [ACPToolCall] = []
    }

    private struct LineView: View {
        @ObservedObject var line: Line
        var sweeps: Bool

        var body: some View {
            ToolRunDisclosure(calls: line.calls)
                .environment(\.arrivedToolIDs, sweeps ? Set(line.calls.map(\.id)) : [])
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(JazTheme.bg)
        }
    }

    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows {
            window.isHidden = true
            window.rootViewController = nil
        }
        windows = []
    }

    func testSweptLineEndsExactlyAsTheSameLineShownStill() async throws {
        let read = ACPToolCall(id: "read", title: "Read store", status: "completed", kind: "read")
        let command = ACPToolCall(id: "command", title: "Run tests", status: "completed", kind: "execute")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let still = Line()
            let swept = Line()
            let stillWindow = try show(LineView(line: still, sweeps: false), style: style)
            let sweptWindow = try show(LineView(line: swept, sweeps: true), style: style)

            still.calls = [read]
            swept.calls = [read]
            try await settles(swept: sweptWindow, still: stillWindow, "The line arriving in \(style)")

            still.calls = [read, command]
            swept.calls = [read, command]
            try await settles(swept: sweptWindow, still: stillWindow, "The phrase joining the line in \(style)")
        }
    }

    /// The swept line differs from the still one while its sweep runs, then
    /// matches it pixel for pixel.
    private func settles(swept: UIWindow, still: UIWindow, _ change: String) async throws {
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNotEqual(pixels(swept), pixels(still), "\(change) did not sweep in")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(pixels(swept), pixels(still), "\(change) did not end as it is drawn still")
    }

    private func show(_ root: LineView, style: UIUserInterfaceStyle) throws -> UIWindow {
        let window = try showInWindow(root, size: CGSize(width: 393, height: 80)).window
        window.overrideUserInterfaceStyle = style
        windows.append(window)
        return window
    }

    private func pixels(_ window: UIWindow) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.pngData()
    }
}
