import XCTest
@testable import jaz

@MainActor
final class StoredThreadCacheTests: XCTestCase {
    private var file: URL!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appending(path: "thread-list-\(UUID().uuidString).json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: file)
    }

    func testRelaunchOpensOnTheLastListOfTheSameServerUntilSignOut() async throws {
        let server = "https://saved.example"
        StoredThreadCache(file: file, server: { server }).setSessions([session("one"), session("two")])
        try await waitUntil { FileManager.default.fileExists(atPath: self.file.path) }

        let relaunched = SessionStore(connection: makeConnection(), cache: StoredThreadCache(file: file, server: { server }))
        XCTAssertEqual(relaunched.sessionItems.map(\.session.id), ["one", "two"])
        XCTAssertTrue(StoredThreadCache(file: file, server: { "https://other.example" }).sessions().isEmpty)

        relaunched.reset()
        try await waitUntil { !FileManager.default.fileExists(atPath: self.file.path) }
        XCTAssertTrue(StoredThreadCache(file: file, server: { server }).sessions().isEmpty)
    }

    private func makeConnection() -> ConnectionStore {
        let defaults = UserDefaults(suiteName: "StoredThreadCacheTests.\(UUID().uuidString)")!
        return ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity())
    }

    private func session(_ id: String) -> JazSession {
        JazSession(
            id: id,
            slug: id,
            status: "idle",
            runtime: "acp",
            createdAt: "2026-10-11T08:00:00Z",
            updatedAt: "2026-10-11T08:00:00Z",
            lastAttentionAt: id == "one" ? "2026-10-11T09:00:00Z" : "2026-10-11T08:00:00Z"
        )
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The saved thread list did not change")
        throw URLError(.timedOut)
    }
}
