import AVFoundation
import UIKit
import XCTest
@testable import jaz

@MainActor
final class PhotoLibraryUploadTests: XCTestCase {
    func testVideoUsesItsContainerAndBytesOnTheDesktopUploadPath() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 32, AVVideoHeightKey: 32
        ])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: 32,
            kCVPixelBufferHeightKey as String: 32
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(frames.pixelBufferPool)
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel), kCVReturnSuccess)
        XCTAssertTrue(frames.append(try XCTUnwrap(pixel), withPresentationTime: .zero))
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 30))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        let expected = try Data(contentsOf: file)
        let upload = try PhotoLibraryUpload(url: file, isVideo: true).upload
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(upload.name.hasSuffix(".mov"))
        XCTAssertEqual(expected, upload.data)
        XCTAssertEqual(upload.mimeType, "video/quicktime")
        XCTAssertEqual(upload.size, upload.data.count)
        XCTAssertEqual(try CloudRunFilePath.normalizeUploadRelpath(upload.name), upload.name)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }
        StubBackendURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/sessions/video-thread/attachments")
            let body = try request.bodyData()
            XCTAssertNotNil(body.range(of: Data("filename=\"\(upload.name)\"\r\nContent-Type: video/quicktime".utf8)))
            XCTAssertNotNil(body.range(of: upload.data))
            return (200, Data("""
                {"id":"att_mov","name":"\(upload.name)","mime_type":"video/quicktime","size":\(upload.size),
                "uri":"/v1/sessions/video-thread/attachments/att_mov/content","server_path":"/tmp/\(upload.name)"}
                """.utf8))
        }
        let repository = RemoteSessionRepository(client: APIClient(baseURL: "https://media.invalid", token: "test-token", session: transport))
        let attachment = try await repository.uploadAttachment(sessionID: "video-thread", attachment: upload, progress: { _ in })
        XCTAssertEqual(attachment.mimeType, "video/quicktime")
        XCTAssertEqual(attachment.size, upload.size)
    }

    func testPhotoUsesItsImageTypeAndOversizedVideoIsRejectedBeforeReading() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let picture = directory.appendingPathComponent("photo.jpg")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
        try XCTUnwrap(image.pngData()).write(to: picture)

        let upload = try PhotoLibraryUpload(url: picture, isVideo: false).upload
        XCTAssertTrue(upload.name.hasSuffix(".png"))
        XCTAssertEqual(upload.mimeType, "image/png")
        XCTAssertEqual(upload.size, upload.data.count)

        let movie = directory.appendingPathComponent("large.mov")
        try Data().write(to: movie)
        let file = try FileHandle(forWritingTo: movie)
        try file.truncate(atOffset: UInt64(CloudRunFilePath.maxUploadSizeBytes + 1))
        try file.close()
        XCTAssertThrowsError(try PhotoLibraryUpload(url: movie, isVideo: true)) { error in
            XCTAssertEqual(error as? PhotoLibraryUpload.Failure, .tooLarge)
        }
    }
}
