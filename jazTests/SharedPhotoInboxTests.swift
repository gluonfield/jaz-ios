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

        let result = try AttachmentUploadLoader.sharedPhotos(in: batch)
        XCTAssertTrue(result.skippedPhotos)
        XCTAssertEqual(result.photos.count, 1)
        let sharedPhoto = try XCTUnwrap(result.photos.first)
        XCTAssertEqual(sharedPhoto.source.lastPathComponent, "0.image")
        let photo = sharedPhoto.upload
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

        let result = try AttachmentUploadLoader.sharedPhotos(in: batch)
        XCTAssertFalse(result.skippedPhotos)
        let photo = try XCTUnwrap(result.photos.first).upload
        XCTAssertTrue(["image/png", "image/jpeg"].contains(photo.mimeType ?? ""))
    }

    func testSharedPhotosSurviveReloadAndOnlyTheRemovedTileStaysGone() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = try SharedPhotoInbox.begin(in: root)
        let png = try XCTUnwrap(Data(base64Encoded: pngFixture))
        try png.write(to: staging.appending(path: "0.image"))
        try png.write(to: staging.appending(path: "1.image"))
        try SharedPhotoInbox.publish(staging, in: root)

        let draft = try await loadDraft(in: root)
        let ids = draft.uploads.map(\.id)
        XCTAssertEqual(ids.count, 2)
        try draft.refresh(in: root)
        XCTAssertNil(draft.nextBatch)
        XCTAssertEqual(draft.uploads.map(\.id), ids)

        let reserved = draft.reserve(Set(ids))
        XCTAssertEqual(reserved, Set(ids))
        XCTAssertTrue(draft.uploads.isEmpty, "A reopened composer must not offer in-flight photos")
        XCTAssertTrue(draft.reserve(Set(ids)).isEmpty)
        draft.release(reserved)
        XCTAssertEqual(draft.uploads.map(\.id), ids, "A failed send returns its photos to the draft")

        let reopened = try await loadDraft(in: root)
        XCTAssertEqual(reopened.uploads.map(\.data), [png, png])
        XCTAssertNil(reopened.remove([try XCTUnwrap(reopened.uploads.first).id]))
        let batch = try XCTUnwrap(SharedPhotoInbox.batches(in: root).first)
        XCTAssertEqual(try SharedPhotoInbox.files(in: batch).map(\.lastPathComponent), ["1.image"])

        let relaunched = try await loadDraft(in: root)
        XCTAssertEqual(relaunched.uploads.map(\.data), [png])
        XCTAssertNil(relaunched.remove([try XCTUnwrap(relaunched.uploads.first).id]))
        XCTAssertTrue(try SharedPhotoInbox.batches(in: root).isEmpty)
        XCTAssertFalse(relaunched.hasPhotos)
    }

    private func loadDraft(in root: URL) async throws -> SharedPhotoDraft {
        let draft = SharedPhotoDraft()
        try draft.refresh(in: root)
        let batch = try XCTUnwrap(draft.nextBatch)
        let failure = await draft.load(batch)
        XCTAssertNil(failure)
        return draft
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
