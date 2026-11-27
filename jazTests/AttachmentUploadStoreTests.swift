import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import jaz

/// A composer's files uploading through the real store to a stubbed
/// backend that drops, refuses or holds each upload as a test asks.
@MainActor
final class AttachmentUploadStoreTests: XCTestCase {
    private struct TimedOut: Error {}

    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var store: AttachmentUploadStore!
    /// How many upload requests reached the backend.
    private var requests = 0
    /// The uploads the link loses before one gets through.
    private var drops = 0
    private var refuses = false
    private var holds = false
    private var held: [CheckedContinuation<Void, Never>] = []
    /// Held uploads the phone gave up on.
    private var abandoned = 0

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] _ in
            try await self.takeUpload()
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AttachmentUploadStoreTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).uploads.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        store = AttachmentUploadStore(connection: connection, retryDelays: [.milliseconds(10), .milliseconds(10)])
    }

    override func tearDown() async throws {
        held.forEach { $0.resume() }
        held = []
        store.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testAnUploadTheLinkDropsIsSentAgain() async throws {
        drops = 2
        let file = attach()

        try await waitUntil { self.state(of: file) == .uploaded(Attachment(id: "stored-3", name: "notes.txt")) }
        XCTAssertEqual(requests, 3)
        XCTAssertFalse(store.hasFailure(in: "thread-1"))
    }

    func testAnUploadThatKeepsDroppingFailsAndIsRetriedOnRequest() async throws {
        drops = 3
        let file = attach()

        try await waitUntil { self.state(of: file)?.failure != nil }
        XCTAssertEqual(requests, 3, "It is tried once and again after each wait")
        XCTAssertTrue(store.hasFailure(in: "thread-1"), "A draft with a file that did not arrive is held back")

        store.retry(file.id)
        try await waitUntil { self.state(of: file) == .uploaded(Attachment(id: "stored-4", name: "notes.txt")) }
        XCTAssertFalse(store.hasFailure(in: "thread-1"))
    }

    /// Sending the same bytes again cannot help a file the server will not take.
    func testAFileTheServerRefusesFailsWithoutBeingSentAgain() async throws {
        refuses = true
        let file = attach()

        try await waitUntil { self.state(of: file) == .failed("attachment exceeds 1 bytes") }
        XCTAssertEqual(requests, 1)
    }

    func testRemovingAFileStopsItsUpload() async throws {
        holds = true
        let file = attach()
        try await waitUntil { self.held.count == 1 }

        store.remove(file.id, from: "thread-1")
        XCTAssertNil(store.transfer(for: file.id))
        XCTAssertTrue(store.draft("thread-1").isEmpty)

        try await waitUntil { self.abandoned == 1 }
    }

    /// A file handed to a send that no composer attached is uploaded then.
    func testAFileNoComposerAttachedUploadsWhenItIsSent() async throws {
        let file = AttachmentUpload(name: "notes.txt", mimeType: "text/plain", size: 2, data: Data("hi".utf8))

        let stored = try await store.uploaded([file], sessionID: "thread-1")

        XCTAssertEqual(stored.map(\.id), ["stored-1"])
        XCTAssertNil(store.transfer(for: file.id))
    }

    /// A photo as the camera stores it: detail in every pixel, taken on its
    /// side and marked to be turned upright.
    func testAPhotoLeavesAtTheSizeAModelReads() throws {
        let width = 3_000
        let height = 2_000
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        arc4random_buf(&pixels, pixels.count)
        let bitmap = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        let photo = NSMutableData()
        let file = try XCTUnwrap(CGImageDestinationCreateWithData(photo, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(
            file, try XCTUnwrap(bitmap?.makeImage()),
            // The tag is written only as a whole number.
            [kCGImagePropertyOrientation: 6 as Int, kCGImageDestinationLossyCompressionQuality: 0.95] as [CFString: Any] as CFDictionary
        )
        XCTAssertTrue(CGImageDestinationFinalize(file))

        let compact = try XCTUnwrap(UploadPicture.compact(photo as Data))

        let image = try XCTUnwrap(UIImage(data: compact.data)?.cgImage)
        XCTAssertEqual(compact.type, .jpeg, "Turning a photo upright must not make it a PNG")
        XCTAssertEqual(image.height, 2_048)
        XCTAssertEqual(Double(image.height) / Double(image.width), 1.5, accuracy: 0.01)
        XCTAssertLessThan(compact.data.count, photo.length / 2)
    }

    func testAPictureWithTransparencyKeepsIt() throws {
        let cutout = UIGraphicsImageRenderer(size: CGSize(width: 3_000, height: 3_000), format: .pixels(opaque: false)).pngData { context in
            for x in stride(from: 0, to: 3_000, by: 10) {
                UIColor(hue: CGFloat(x % 360) / 360, saturation: 1, brightness: 1, alpha: 0.5).setFill()
                context.fill(CGRect(x: x, y: x, width: 10, height: 3_000 - x))
            }
        }

        let compact = try XCTUnwrap(UploadPicture.compact(cutout))

        XCTAssertEqual(compact.type, .png)
        let image = try XCTUnwrap(UIImage(data: compact.data)?.cgImage)
        XCTAssertEqual(image.width, 2_048)
        XCTAssertFalse([.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo))
    }

    /// Encoding a picture again must never make the upload larger.
    func testAPictureAlreadySmallIsLeftAsItIs() {
        let small = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: .pixels(opaque: true)).jpegData(withCompressionQuality: 0.3) { context in
            for x in 0..<64 {
                UIColor(hue: CGFloat(x * 37 % 64) / 64, saturation: 1, brightness: 1, alpha: 1).setFill()
                context.fill(CGRect(x: x, y: 0, width: 1, height: 64))
            }
        }

        XCTAssertNil(UploadPicture.compact(small))
        XCTAssertNil(UploadPicture.compact(Data("not a picture".utf8)))
    }

    @discardableResult
    private func attach() -> AttachmentUpload {
        let file = AttachmentUpload(name: "notes.txt", mimeType: "text/plain", size: 2, data: Data("hi".utf8))
        store.attach(file, to: "thread-1", sessionID: "thread-1")
        return file
    }

    private func state(of file: AttachmentUpload) -> AttachmentTransferState? {
        store.transfer(for: file.id)?.state
    }

    private func takeUpload() async throws -> (Int, Data) {
        requests += 1
        if holds {
            await withTaskCancellationHandler {
                await withCheckedContinuation { upload in
                    held.append(upload)
                }
            } onCancel: {
                Task { @MainActor in
                    self.abandoned += 1
                }
            }
        }
        if drops > 0 {
            drops -= 1
            throw URLError(.networkConnectionLost)
        }
        if refuses {
            return (413, Data(#"{"error":"attachment exceeds 1 bytes"}"#.utf8))
        }
        return (200, Data(#"{"id":"stored-\#(requests)","name":"notes.txt"}"#.utf8))
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw TimedOut()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private extension UIGraphicsImageRendererFormat {
    /// One pixel a point, as a picture's own size is counted.
    static func pixels(opaque: Bool) -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return format
    }
}
