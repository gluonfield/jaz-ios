import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// How a thread page shares its height and its view between the transcript
/// and the dock.
@MainActor
final class ThreadScaffoldLayoutTests: XCTestCase {
    /// Above the keyboard there is little height. A long message with an
    /// image attached keeps every line and takes the height from the
    /// transcript, as the same message without the image does.
    func testAMessageWithAnAttachmentKeepsItsLinesAboveAShortTranscript() async throws {
        let roomy = try await messageHeight(windowHeight: 874)
        let short = try await messageHeight(windowHeight: 320)
        XCTAssertEqual(short, roomy, accuracy: 0.5, "The message field was squeezed to \(short) of \(roomy) points")
    }

    /// Scrolled back from the latest message, the transcript keeps drawing
    /// behind the dock, so it shows around the composer's cards.
    func testTranscriptScrolledUpShowsBehindTheDock() async throws {
        let shown = try showInWindow(
            ThreadScaffold {
                TranscriptScrollContainer(
                    position: .constant(ScrollPosition(idType: String.self)),
                    isNearBottom: .constant(true),
                    sizeChangeAnchor: .bottom,
                    onUserInteraction: {},
                    onTap: {}
                ) {
                    Color.red
                        .frame(height: 3000)
                }
            } dock: {
                Color.clear
                    .frame(height: 160)
            },
            size: CGSize(width: 402, height: 874)
        )
        defer { shown.window.isHidden = true }
        shown.window.backgroundColor = .white
        var scroll: UIScrollView?
        let settled = await layoutSettles(shown.window) {
            scroll = shown.window.descendants(of: UIScrollView.self).first
            return (scroll?.contentSize.height ?? 0) >= 3000
        }
        XCTAssertTrue(settled)
        let transcript = try XCTUnwrap(scroll)
        transcript.setContentOffset(CGPoint(x: 0, y: transcript.contentSize.height - transcript.bounds.height - 400), animated: false)
        let transcriptBottom = transcript.convert(transcript.bounds, to: shown.window).maxY
        XCTAssertLessThan(transcriptBottom, 874 - 150, "The dock should sit below the transcript")
        let behindDock = try redness(of: picture(of: shown.window), at: CGPoint(x: 0, y: transcriptBottom + 40))
        XCTAssertGreaterThan(behindDock, wholeRed, "The dock showed a blank strip instead of the transcript")
    }

    /// Scrolled back, the transcript fades into the background under the
    /// title: gone at the top of the screen, whole where its own area begins.
    func testTranscriptScrolledUpFadesOutUnderTheTitle() async throws {
        let shown = try showInWindow(
            NavigationStack {
                TranscriptScrollContainer(
                    position: .constant(ScrollPosition(idType: String.self)),
                    isNearBottom: .constant(true),
                    sizeChangeAnchor: .bottom,
                    onUserInteraction: {},
                    onTap: {}
                ) {
                    Color.red
                        .frame(height: 3000)
                }
                .background(JazTheme.bg)
                .navigationTitle("Planner")
                .navigationBarTitleDisplayMode(.inline)
            },
            size: CGSize(width: 402, height: 874)
        )
        defer { shown.window.isHidden = true }
        var scroll: UIScrollView?
        let settled = await layoutSettles(shown.window) {
            scroll = shown.window.descendants(of: UIScrollView.self).first
            return (scroll?.contentSize.height ?? 0) >= 3000
        }
        XCTAssertTrue(settled)
        let transcript = try XCTUnwrap(scroll)
        transcript.setContentOffset(CGPoint(x: 0, y: 1000), animated: false)
        let chrome = transcript.adjustedContentInset.top
        XCTAssertGreaterThan(chrome, 40, "The title must inset the transcript")
        XCTAssertTrue(transcript.topEdgeEffect.isHidden, "The system must draw no blur over the transcript")

        // Clear of the centred title.
        let image = picture(of: shown.window)
        let atTheTop = try redness(of: image, at: CGPoint(x: 40, y: 2))
        let midFade = try redness(of: image, at: CGPoint(x: 40, y: chrome - 20))
        let below = try redness(of: image, at: CGPoint(x: 40, y: chrome + 20))
        XCTAssertLessThan(atTheTop, 10, "The transcript showed behind the status bar")
        XCTAssertGreaterThan(midFade, 40, "The transcript was cut off instead of fading")
        XCTAssertLessThan(midFade, wholeRed - 40, "The transcript did not fade under the title")
        XCTAssertGreaterThan(below, wholeRed, "The fade reached into the transcript's own area")
    }

    /// The least redness of the transcript's fill drawn whole.
    private let wholeRed = 150

    private func picture(of window: UIWindow) -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    /// How much more red than green the picture holds at a point, of 255:
    /// none in the neutral background, most in the transcript's red fill.
    private func redness(of image: UIImage, at point: CGPoint) throws -> Int {
        let patch = CGRect(x: point.x * image.scale, y: point.y * image.scale, width: 10, height: 10)
        let cropped = try XCTUnwrap(image.cgImage?.cropping(to: patch))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel[0]) - Int(pixel[1])
    }

    private func messageHeight(windowHeight: CGFloat) async throws -> CGFloat {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }
        let data = try XCTUnwrap(picture.pngData())
        let attachment = AttachmentUpload(name: "photo.png", mimeType: "image/png", size: data.count, data: data)
        let shown = try showInWindow(
            ThreadScaffold {
                Color.clear
            } dock: {
                VStack(spacing: 6) {
                    DraftAttachmentTiles(attachments: [attachment], onRemove: { _ in })
                    TextField("Message", text: .constant("One\nTwo\nThree\nFour\nFive\nSix"), axis: .vertical)
                        .lineLimit(1...6)
                }
            },
            size: CGSize(width: 402, height: windowHeight)
        )
        defer { shown.window.isHidden = true }
        var height: CGFloat = 0
        let settled = await layoutSettles(shown.window) {
            height = shown.window.descendants(of: UITextView.self).first?.bounds.height ?? 0
            return height > 0
        }
        XCTAssertTrue(settled)
        return height
    }
}
