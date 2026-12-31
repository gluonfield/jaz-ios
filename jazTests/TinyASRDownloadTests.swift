import XCTest
@testable import jaz

private final class ModelURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    override class func responseHeaders(to request: URLRequest) -> [String: String] {
        guard request.value(forHTTPHeaderField: "Range") != nil else { return [:] }
        return ["Content-Range": "bytes 16-47/48"]
    }
}

@MainActor
final class TinyASRDownloadTests: XCTestCase {
    private let payload = Data("TinyASR verification payload".utf8)

    private func fixture() throws -> (TinyASRDownload, Data) {
        let bytes = try XCTUnwrap(Data(base64Encoded: "H4sIAAAAAAACAwvJzKt0DA5SKEstykzLTE4syczPUyhIrMzJT0wBAGxtyZUcAAAA"))
        let asset = TinyASRAsset(path: "test.gz", filename: "test", bytes: bytes.count, sha256: TinyASRModelStore.sha256Hex(bytes))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let download = TinyASRDownload(asset: asset, source: try XCTUnwrap(URL(string: "https://model.invalid/test.gz")), target: target)
        download.configuration.protocolClasses = [ModelURLProtocol.self]
        addTeardownBlock { @MainActor in
            StubBackendURLProtocol.handler = nil
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.removeItem(at: download.partial)
        }
        return (download, bytes)
    }

    func testInterruptedTransferResumesAtLastSavedByte() async throws {
        let (download, bytes) = try fixture()
        var attempts = 0
        StubBackendURLProtocol.handler = { request in
            attempts += 1
            if attempts == 1 { return (200, bytes.prefix(16)) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=16-")
            return (206, bytes.suffix(32))
        }
        var retryOffset: Int?
        try await download.install { received, state in
            if state == .retrying { retryOffset = received }
        }
        XCTAssertEqual(retryOffset, 16)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(try Data(contentsOf: download.target), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.partial.path))
    }

    func testTimeoutThenFullResponseReplacesPartialInsteadOfAppending() async throws {
        let (download, bytes) = try fixture()
        try bytes.prefix(16).write(to: download.partial)
        var attempts = 0
        StubBackendURLProtocol.handler = { request in
            attempts += 1
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=16-")
            if attempts == 1 { throw URLError(.timedOut) }
            return (200, bytes)
        }
        try await download.install { _, _ in }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(try Data(contentsOf: download.target), payload)
    }

    func testWrongRangeCannotCorruptSavedBytes() async throws {
        let (download, bytes) = try fixture()
        try bytes.prefix(8).write(to: download.partial)
        StubBackendURLProtocol.handler = { _ in (206, bytes.suffix(32)) }
        do {
            try await download.install { _, _ in }
            XCTFail("Accepted a range with a gap")
        } catch TinyASRModelError.downloadFailed { }
        XCTAssertEqual(try Data(contentsOf: download.partial), Data(bytes.prefix(8)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.target.path))
    }

    func testCancellationDuringRetryKeepsProgressForNextAttempt() async throws {
        let (download, bytes) = try fixture()
        StubBackendURLProtocol.handler = { _ in (200, bytes.prefix(16)) }
        let retry = expectation(description: "Partial download saved")
        let task = Task {
            try await download.install { _, state in
                if state == .retrying { retry.fulfill() }
            }
        }
        await fulfillment(of: [retry], timeout: 5)
        task.cancel()
        do {
            try await task.value
            XCTFail("A cancelled transfer should not install a model")
        } catch is CancellationError { }
        XCTAssertEqual(try Data(contentsOf: download.partial), Data(bytes.prefix(16)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.target.path))
    }

    func testBadChecksumNeverReplacesAnInstalledModel() async throws {
        let (download, bytes) = try fixture()
        try payload.write(to: download.target)
        StubBackendURLProtocol.handler = { _ in (200, Data(repeating: 0, count: bytes.count)) }
        do {
            try await download.install { _, _ in }
            XCTFail("Installed unverified bytes")
        } catch TinyASRModelError.checksumMismatch { }
        XCTAssertEqual(try Data(contentsOf: download.target), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.partial.path))
    }
}
