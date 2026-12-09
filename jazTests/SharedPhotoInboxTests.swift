import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import jaz

@MainActor
final class SharedPhotoInboxTests: XCTestCase {
    private let pngFixture = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4zyVXDwAE2gGnnmH3JgAAAABJRU5ErkJggg=="

    func testOnlyPublishedBatchesAreImportedInFileOrder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(try SharedPhotoInbox.batches(in: root).isEmpty)
        let staging = try SharedPhotoInbox.begin(in: root)
        try Data([2]).write(to: staging.appending(path: "1.image"))
        try Data([1]).write(to: staging.appending(path: "0.image"))
        XCTAssertTrue(try SharedPhotoInbox.batches(in: root).isEmpty)

        try SharedPhotoInbox.publish(staging, in: root)
        let batch = try XCTUnwrap(SharedPhotoInbox.batches(in: root).first)
        XCTAssertEqual(try SharedPhotoInbox.files(in: batch).map { $0.lastPathComponent }, ["0.image", "1.image"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testReadUsesTheRealImageTypeAndKeepsValidPhotosInMixedBatch() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = try SharedPhotoInbox.begin(in: root)
        let png = try XCTUnwrap(Data(base64Encoded: pngFixture))
        try png.write(to: staging.appending(path: "0.image"))
        try Data("not a photo".utf8).write(to: staging.appending(path: "1.image"))
        try SharedPhotoInbox.publish(staging, in: root)
        let batch = try XCTUnwrap(SharedPhotoInbox.batches(in: root).first)

        let result = AttachmentUploadLoader.sharedPhotos(in: batch)
        XCTAssertTrue(result.skippedPhotos)
        XCTAssertEqual(result.uploads.count, 1)
        let photo = try XCTUnwrap(result.uploads.first)
        XCTAssertEqual(photo.mimeType, "image/png")
        XCTAssertTrue(photo.name.hasSuffix(".png"))
        XCTAssertEqual(photo.size, photo.data.count)
    }

    func testConvertsUnsupportedStillImagesForInlineTurns() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = try SharedPhotoInbox.begin(in: root)
        let png = try XCTUnwrap(Data(base64Encoded: pngFixture))
        let input = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(input, 0, nil))
        let file = staging.appending(path: "0.image")
        let tiff = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(tiff, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(tiff))
        try SharedPhotoInbox.publish(staging, in: root)
        let batch = try XCTUnwrap(SharedPhotoInbox.batches(in: root).first)

        let result = AttachmentUploadLoader.sharedPhotos(in: batch)
        XCTAssertFalse(result.skippedPhotos)
        let photo = try XCTUnwrap(result.uploads.first)
        XCTAssertTrue(["image/png", "image/jpeg"].contains(photo.mimeType ?? ""))
    }

    func testAppEmbedsAnImageShareExtensionWithMatchingVersion() throws {
        let directory = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let bundle = try XCTUnwrap(Bundle(url: directory.appending(path: "JazShare.appex")))
        let info = try XCTUnwrap(bundle.infoDictionary)
        let attributes = try XCTUnwrap(info["NSExtension"] as? [String: Any])
        XCTAssertEqual(attributes["NSExtensionPointIdentifier"] as? String, "com.apple.share-services")
        XCTAssertEqual(attributes["NSExtensionPrincipalClass"] as? String, "JazShare.ShareViewController")
        let rules = (attributes["NSExtensionAttributes"] as? [String: Any])?["NSExtensionActivationRule"] as? [String: Int]
        XCTAssertEqual(rules, ["NSExtensionActivationSupportsImageWithMaxCount": SharedPhotoInbox.maximumPhotos])
        for key in ["CFBundleVersion", "CFBundleShortVersionString"] {
            XCTAssertEqual(info[key] as? String, Bundle.main.infoDictionary?[key] as? String)
        }
    }
}
