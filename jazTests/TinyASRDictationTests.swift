import XCTest
@testable import jaz

final class TinyASRDictationTests: XCTestCase {
    func testOnlyRevisableEndingIsHighlightedAndCommitsStayPreviews() throws {
        var committed: [String] = []
        let first = try XCTUnwrap(TinyASRWorker.applySessionEvents(
            json: #"[{"type":"commit","words":[{"text":"Send"}]},{"type":"partial","open":[{"text":"this"},{"text":"to"}],"tail":[{"text":"my"},{"text":"team"}]}]"#,
            committed: &committed
        ))
        XCTAssertEqual(first.text, "Send this to my team")
        XCTAssertEqual(first.liveEnding, "this to my team")
        let correction = try XCTUnwrap(TinyASRWorker.applySessionEvents(
            json: #"[{"type":"partial","open":[{"text":"this"},{"text":"to"}],"tail":[{"text":"github"},{"text":"!","join":true}]}]"#,
            committed: &committed
        ))
        XCTAssertEqual(correction.text, "Send this to GitHub!")
        XCTAssertEqual(correction.liveEnding, "this to GitHub!")
        let settled = try XCTUnwrap(TinyASRWorker.applySessionEvents(
            json: #"[{"type":"commit","words":[{"text":"this"},{"text":"to"},{"text":"github!"}]}]"#,
            committed: &committed
        ))
        XCTAssertEqual(settled.text, correction.text)
        XCTAssertEqual(settled.liveEnding, "")
        XCTAssertFalse(settled.isFinal)
    }

    func testLaterSessionEventsSupersedeTentativeWordsInTheSameBatch() throws {
        var committed: [String] = []
        let commit = try XCTUnwrap(TinyASRWorker.applySessionEvents(
            json: #"[{"type":"partial","tail":[{"text":"Hello"}]},{"type":"commit","words":[{"text":"Hello"}]}]"#,
            committed: &committed
        ))
        XCTAssertEqual(commit.text, "Hello")
        XCTAssertTrue(commit.liveEnding.isEmpty)
        let replacement = try XCTUnwrap(TinyASRWorker.applySessionEvents(
            json: #"[{"type":"partial","tail":[{"text":"there"}]},{"type":"replace","words":[{"text":"Hi"}]}]"#,
            committed: &committed
        ))
        XCTAssertEqual(replacement.text, "Hi")
        XCTAssertTrue(replacement.liveEnding.isEmpty)
        XCTAssertEqual(TinyASRWorker.applySessionEvents(json: #"[{"type":"replace","words":[]}]"#, committed: &committed)?.text, "")
        XCTAssertEqual(TinyASRWorker.applySessionEvents(json: #"[{"type":"partial","tail":[]}]"#, committed: &committed)?.text, "")
        XCTAssertNil(TinyASRWorker.applySessionEvents(json: #"[{"type":"eou"}]"#, committed: &committed))
    }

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

    @MainActor
    func testOneRowPerLanguageAndFirstDownloadBecomesActive() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "dev.jaz.tinyasr.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suite)
        }
        let store = TinyASRModelStore(directory: dir, defaults: defaults)
        let rows = store.languages
        let codes = Set(TinyASRCatalog.packs.flatMap(\.languages))
        XCTAssertEqual(rows.count, codes.count)
        XCTAssertEqual(Set(rows.map(\.id)), codes)
        XCTAssertEqual(rows.filter { $0.matches("english") }.map(\.id), ["en"])
        XCTAssertTrue(rows.contains { $0.id == "de" && $0.matches("DE") })

        // Stage completed files after loading the empty store; no network or native models needed.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: store.assetURL(TinyASRCatalog.vadAsset))
        let spanish = try XCTUnwrap(rows.first { $0.id == "es" })
        try Data().write(to: store.assetURL(spanish.pack.asset))
        try await store.download(spanish)
        XCTAssertEqual(store.selectedLang, "es")
        let russian = try XCTUnwrap(rows.first { $0.id == "ru" })
        try Data().write(to: store.assetURL(russian.pack.asset))
        try await store.download(russian)
        XCTAssertEqual(store.selectedLang, "es")
        try store.selectPack(russian.pack.id, lang: "en")
        XCTAssertEqual(store.languages.first { $0.id == "en" }?.pack.id, russian.pack.id)
        try store.removePack(russian.pack.id)
        XCTAssertEqual(store.selectedLang, "en")
        XCTAssertEqual(store.selectedPackID, spanish.pack.id)
    }

    func testDownloadMessagesDoNotExposeFilenamesOrEngineNames() {
        let file = TinyASRCatalog.vadAsset.filename
        let errors: [TinyASRModelError] = [.downloadFailed(file), .checksumMismatch(file), .decompressionFailed(file)]
        let states: [TinyASRDownload.State] = [.downloading, .waiting, .retrying, .verifying]
        for message in errors.map(\.localizedDescription) + states.map(\.label) {
            for detail in [file, "TinyASR", "model", "checksum"] {
                XCTAssertFalse(message.localizedCaseInsensitiveContains(detail), message)
            }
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
