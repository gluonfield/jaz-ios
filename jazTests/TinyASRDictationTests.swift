import XCTest
@testable import jaz

final class TinyASRDictationTests: XCTestCase {
    func testEmptyStopRunsWorkerTeardownWithoutReenteringItsQueue() async throws {
        // No model needed: even an empty worker executes the deferred cleanup.
        weak var released: TinyASRWorker?
        do {
            let worker = TinyASRWorker(lang: "en")
            released = worker
            worker.enqueue([0]) { _ in XCTFail("Unexpected partial") }
            let first = try await worker.finalize()
            XCTAssertEqual(first, "")
            worker.enqueue([0]) { _ in XCTFail("Late audio after Stop") }
            let repeated = try await worker.finalize()
            XCTAssertEqual(repeated, "")
        }
        XCTAssertNil(released)
    }

    func testCancelledStopStillTearsDownOnTheWorkerQueue() async throws {
        let worker = TinyASRWorker(lang: "en")
        let stop = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await worker.finalize()
        }
        do {
            _ = try await stop.value
            XCTFail("Cancelled Stop returned a transcript")
        } catch is CancellationError {}
        let repeated = try await worker.finalize()
        XCTAssertEqual(repeated, "")
    }

    func testCatalogPins38PacksAndDefaultsToEnglish() {
        XCTAssertEqual(TinyASRCatalog.packs.count, 38)
        XCTAssertEqual(TinyASRCatalog.defaultPackID, "en-es-it-pt")
        XCTAssertEqual(TinyASRCatalog.defaultLang, "en")
        XCTAssertTrue(TinyASRCatalog.techVocabulary.count <= 32)
        XCTAssertEqual(TinyASRCatalog.vadAsset.sha256.count, 64)
        var seen = Set<String>()
        for pack in TinyASRCatalog.packs {
            XCTAssertTrue(seen.insert(pack.id).inserted)
            XCTAssertEqual(pack.asset.sha256.count, 64)
            XCTAssertTrue(pack.languages.contains(pack.defaultLang))
        }
    }

    func testCanonicalizesShortHomophonesAndCasing() {
        XCTAssertEqual(
            TinyASRCatalog.canonicalize("Debug Jazz desktop with Gvisor, Kubectl, Oauth, and Typescript."),
            "Debug Jaz desktop with gVisor, kubectl, OAuth, and TypeScript."
        )
        XCTAssertEqual(TinyASRCatalog.canonicalize("jazzier music"), "jazzier music")
    }

    func testPadsAudioFrontAndBack() {
        let input = [Float](repeating: 0.25, count: 100)
        let padded = TinyASRWorker.padAudio(input)
        XCTAssertEqual(padded.count, 3_200 + 100 + 4_800)
        XCTAssertTrue(padded[0..<3_200].allSatisfy { $0 == 0 })
        XCTAssertTrue(padded[3_200..<3_300].allSatisfy { $0 == 0.25 })
        XCTAssertTrue(padded[3_300..<padded.count].allSatisfy { $0 == 0 })
    }

    func testSHA256AndGunzipRoundTrip() throws {
        let sample = Data("TinyASR verification payload".utf8)
        XCTAssertEqual(
            TinyASRModelStore.sha256Hex(sample),
            "dd4c2d6367e282208301f6b2bfb9f12c839449a3b02c7c9924fc44a34012b8b9"
        )
        XCTAssertThrowsError(try TinyASRModelStore.gunzip(Data([0x00, 0x01]), name: "bad.gz"))
    }

    @MainActor
    func testModelStoreSelectAndRemovePersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jaz-tinyasr-test-\(UUID().uuidString)")
        let suiteName = "dev.jaz.tinyasr.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suiteName)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = TinyASRModelStore(directory: dir, defaults: defaults)
        XCTAssertEqual(store.selectedPackID, "en-es-it-pt")
        XCTAssertThrowsError(try store.selectPack("fr-de"))

        try Data("vad".utf8).write(to: dir.appendingPathComponent("silero_vad.onnx"))
        try Data("en".utf8).write(to: dir.appendingPathComponent("en-es-it-pt.tzf"))
        try Data("fr".utf8).write(to: dir.appendingPathComponent("fr-de.tzf"))

        try store.selectPack("fr-de", lang: "de")
        XCTAssertEqual(store.selectedPackID, "fr-de")
        XCTAssertEqual(store.selectedLang, "de")

        let reloaded = TinyASRModelStore(directory: dir, defaults: defaults)
        XCTAssertEqual(reloaded.selectedPackID, "fr-de")
        XCTAssertEqual(reloaded.selectedLang, "de")

        try reloaded.removePack("fr-de")
        XCTAssertFalse(reloaded.installedPackIDs.contains("fr-de"))
        XCTAssertEqual(reloaded.selectedPackID, "en-es-it-pt")
        XCTAssertEqual(reloaded.selectedLang, "en")
    }
}
