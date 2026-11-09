import XCTest
@testable import jaz

@MainActor
final class ConnectionStoreTests: XCTestCase {
    func testWebSocketCredentialsUseHeaderAndSecureURLs() async throws {
        var checkedAccess = false
        ConnectionURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/health")
            checkedAccess = true
            return self.verifiedReply(request)
        }
        let task = try await APIClient(baseURL: freshTarget(), token: "sensitive-device-token", session: session)
            .webSocketTask("/v1/sessions/thread/terminal")
        XCTAssertTrue(checkedAccess)
        XCTAssertEqual(task.originalRequest?.url?.scheme, "wss")
        XCTAssertNil(task.originalRequest?.url?.query)
        XCTAssertEqual(task.originalRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer sensitive-device-token")
    }

    func testEnrollmentUsesHTTPSForLoopbackLookalikesAndHTTPForIPv6Loopback() async throws {
        for (input, expected) in [
            ("localhost.lookalike.invalid:5299", "https://localhost.lookalike.invalid:5299"),
            ("127.0.0.1.lookalike.invalid:5299", "https://127.0.0.1.lookalike.invalid:5299"),
            ("[::1]:5299", "http://[::1]:5299")
        ] {
            targets.append(expected)
            var requests: [URLRequest] = []
            ConnectionURLProtocol.handler = { request in
                requests.append(request)
                if request.url!.path == "/v1/devices/register" {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer invite_once")
                    return (200, #"{"device":{"id":"device-123"},"token":"device-token"}"#)
                }
                return self.verifiedReply(request)
            }
            let store = makeStore()
            defer { store.signOut() }
            let error = await store.connect(rawURL: input + "#key=invite_once")
            XCTAssertNil(error)
            XCTAssertEqual(store.status, .connected)
            XCTAssertEqual(store.baseURL, expected)
            XCTAssertEqual(requests.count, 3)
            XCTAssertTrue(requests.allSatisfy { $0.url!.absoluteString.hasPrefix(expected + "/") })
            store.signOut()
        }
    }

    private var settings: BackendSettings!
    private var session: URLSession!
    private var targets: [String] = []

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "ConnectionStoreTests.\(UUID().uuidString)")!
        settings = BackendSettings(defaults: defaults)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConnectionURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        for target in targets {
            settings.setToken(nil, for: target)
        }
        session.invalidateAndCancel()
        ConnectionURLProtocol.handler = nil
    }

    // Matches backend/internal/httpapi/devices/handler.go CreatePairing:
    // the public response has pairing + pairing_secret, with no top-level device.
    private let pending = """
    {"pairing":{"id":"pair-123","device_id":"device-123","status":"pending","device":{"id":"device-123"}},"pairing_secret":"pair-secret"}
    """

    func testManualPairingUsesPublicContractAndApprovalActivatesDeviceToken() async throws {
        let target = freshTarget()
        var requests: [URLRequest] = []
        ConnectionURLProtocol.handler = { request in
            requests.append(request)
            switch request.url!.path {
            case "/v1/devices/pairing-requests":
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Client-Platform"), "mobile")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Device-ID")?.count, 64)
                XCTAssertFalse(request.value(forHTTPHeaderField: "X-Jaz-Device-Public-Key")!.isEmpty)
                return (202, self.pending)
            case "/v1/devices/pairing-requests/pair-123":
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Pairing-Secret"), "pair-secret")
                return (200, #"{"pairing":{"id":"pair-123","status":"approved"},"token":"device-token"}"#)
            case "/health":
                return (200, #"{"ok":true,"auth_required":true}"#)
            case "/v1/auth/check":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
                return (200, #"{"ok":true,"auth_kind":"device"}"#)
            default:
                throw URLError(.badURL)
            }
        }
        let store = makeStore()
        defer { store.signOut() }
        let error = await store.connect(rawURL: target)
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .pairingPending(pairingID: "pair-123", deviceID: "device-123"))
        XCTAssertTrue(settings.token(for: target).isEmpty, "Pending pairing secrets stay in memory")
        try await waitUntil { store.status == .connected }
        XCTAssertEqual(settings.token(for: target), "device-token")
        XCTAssertEqual(settings.storedBaseURL(), target)
        XCTAssertNotNil(store.repository)
        XCTAssertEqual(requests.count, 4)
        store.signOut()
    }

    func testRootKeyConnectionLinkRegistersApprovedDevice() async throws {
        let target = freshTarget()
        ConnectionURLProtocol.handler = { request in
            if request.url!.path == "/v1/devices/register" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer root-secret")
                return (200, #"{"device":{"id":"device-123"},"token":"device-token"}"#)
            }
            return self.verifiedReply(request)
        }
        let store = makeStore()
        defer { store.signOut() }
        let error = await store.connect(rawURL: target + "/#/connect?key=root-secret")
        XCTAssertNil(error)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(settings.token(for: target), "device-token")
        store.signOut()
    }

    func testInvitationFragmentRegistersAndActivatesOnlyTheDeviceToken() async throws {
        let target = freshTarget()
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            paths.append(path)
            XCTAssertNil(request.url?.fragment)
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Client-Platform"), "mobile")
            if path == "/v1/devices/register" {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer invite_jaz_synthetic-only")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Device-ID")?.count, 64)
                XCTAssertFalse(try XCTUnwrap(request.value(forHTTPHeaderField: "X-Jaz-Device-Public-Key")).isEmpty)
                return (200, #"{"device":{"id":"device-123"},"token":"synthetic-device-token"}"#)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-device-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Jaz-Device-Public-Key"))
            return self.verifiedReply(request)
        }
        let store = makeStore()
        defer { store.signOut() }
        let error = await store.connect(rawURL: target + "#key=invite_jaz_synthetic%2Donly")
        XCTAssertNil(error)
        XCTAssertEqual(paths, ["/v1/devices/register", "/health", "/v1/auth/check"])
        XCTAssertEqual(store.status, .connected)
        XCTAssertNotNil(store.repository)
        XCTAssertEqual(settings.storedBaseURL(), target)
        XCTAssertEqual(settings.token(for: target), "synthetic-device-token")
    }

    func testRejectedInvitationShowsTheServerErrorWithoutCreatingAPairingRequest() async throws {
        let target = freshTarget()
        var paths: [String] = []
        ConnectionURLProtocol.handler = { request in
            paths.append(try XCTUnwrap(request.url?.path))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer invite_jaz_synthetic-expired")
            return (401, #"{"error":"unauthorized"}"#)
        }
        let store = makeStore()
        defer { store.signOut() }
        let error = await store.connect(rawURL: target + "#key=invite_jaz_synthetic-expired")
        XCTAssertEqual(error, "unauthorized")
        XCTAssertEqual(store.status, .failed("unauthorized"))
        XCTAssertEqual(paths, ["/v1/devices/register"])
        XCTAssertNil(store.repository)
        XCTAssertNil(settings.storedBaseURL())
        XCTAssertEqual(settings.token(for: target), "")
    }

    func testEscapeAndNewServerIgnoreDelayedInvitationRegistration() async throws {
        for connectNewServer in [false, true] {
            let oldTarget = freshTarget()
            let newTarget = freshTarget()
            let gate = ResponseGate()
            var oldPaths: [String] = []
            ConnectionURLProtocol.handler = { request in
                if request.url?.host == URL(string: oldTarget)?.host {
                    oldPaths.append(try XCTUnwrap(request.url?.path))
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer invite_jaz_synthetic-old")
                    await gate.wait()
                    return (200, #"{"device":{"id":"old-device"},"token":"old-device-token"}"#)
                }
                if request.url?.path == "/v1/devices/register" {
                    return (200, #"{"device":{"id":"new-device"},"token":"new-device-token"}"#)
                }
                return self.verifiedReply(request)
            }
            let store = makeStore()
            defer { store.signOut() }
            let task = Task { await store.connect(rawURL: oldTarget + "#key=invite_jaz_synthetic-old") }
            try await waitUntil { gate.started }
            XCTAssertEqual(store.status, .checking)
            store.signOut()
            if connectNewServer {
                await store.connect(rawURL: newTarget + "#key=invite_jaz_synthetic-new")
            }
            gate.release()
            await task.value
            XCTAssertEqual(oldPaths, ["/v1/devices/register"])
            XCTAssertEqual(settings.token(for: oldTarget), "")
            if connectNewServer {
                XCTAssertEqual(store.status, .connected)
                XCTAssertEqual(store.baseURL, newTarget)
                XCTAssertEqual(settings.storedBaseURL(), newTarget)
                XCTAssertEqual(settings.token(for: newTarget), "new-device-token")
            } else {
                assertSignedOut(store, target: oldTarget)
            }
            store.signOut()
        }
    }

    func testRejectedPollUsesTerminalStatusFrom200Response() async throws {
        let target = freshTarget()
        ConnectionURLProtocol.handler = { _ in
            (200, #"{"pairing":{"id":"pair-123","device_id":"device-123","status":"rejected","device":{"id":"device-123"}}}"#)
        }
        let service = DeviceAuthService(identityHeaders: [:], session: session)
        let result = try await service.pollPairing(baseURL: target, pairingID: "pair-123", secret: "pair-secret")
        XCTAssertEqual(result, .rejected)
    }

    func testRejectedExpiredAndUnauthorizedPairingStopWaiting() async throws {
        for (status, body, message) in [
            (200, #"{"pairing":{"id":"pair-123","status":"rejected"}}"#, "declined"),
            (410, #"{"pairing":{"id":"pair-123","status":"expired"}}"#, "expired"),
            (401, #"{"error":"invalid pairing secret"}"#, "invalid pairing secret")
        ] {
            let target = freshTarget()
            ConnectionURLProtocol.handler = { request in
                if request.httpMethod == "POST" {
                    return (202, self.pending)
                }
                return (status, body)
            }
            let store = makeStore()
            defer { store.signOut() }
            await store.connect(rawURL: target)
            try await waitUntil {
                if case .failed = store.status {
                    return true
                }
                return false
            }
            guard case let .failed(error) = store.status else { return XCTFail("Expected terminal error") }
            XCTAssertTrue(error.contains(message))
            XCTAssertNil(store.repository)
            XCTAssertTrue(settings.token(for: target).isEmpty)
            store.signOut()
        }
    }

    func testCancelDuringRegistrationDoesNotRestorePendingState() async throws {
        let target = freshTarget()
        let gate = ResponseGate()
        ConnectionURLProtocol.handler = { _ in
            await gate.wait()
            return (202, self.pending)
        }
        let store = makeStore()
        defer { store.signOut() }
        let task = Task { await store.connect(rawURL: target) }
        try await waitUntil { gate.started }
        store.signOut()
        gate.release()
        await task.value
        assertSignedOut(store, target: target)
    }

    func testCancelDuringApprovedTokenVerificationDoesNotReconnect() async throws {
        let target = freshTarget()
        let gate = ResponseGate()
        ConnectionURLProtocol.handler = { request in
            switch request.url!.path {
            case "/v1/devices/pairing-requests":
                return (202, self.pending)
            case "/v1/devices/pairing-requests/pair-123":
                return (200, #"{"pairing":{"id":"pair-123","status":"approved"},"token":"device-token"}"#)
            case "/v1/auth/check":
                await gate.wait()
                return (200, #"{"ok":true,"auth_kind":"device"}"#)
            default:
                return self.verifiedReply(request)
            }
        }
        let store = makeStore()
        defer { store.signOut() }
        await store.connect(rawURL: target)
        try await waitUntil { gate.started }
        store.cancelPairing()
        gate.release()
        try await Task.sleep(for: .milliseconds(150))
        assertSignedOut(store, target: target)
    }

    func testNewServerWinsOverDelayedOldVerification() async throws {
        let oldTarget = freshTarget()
        let newTarget = freshTarget()
        settings.setToken("old-device", for: oldTarget)
        let gate = ResponseGate()
        ConnectionURLProtocol.handler = { request in
            if request.url!.absoluteString == oldTarget + "/v1/auth/check" {
                await gate.wait()
                return (200, #"{"ok":true,"auth_kind":"device"}"#)
            }
            if request.httpMethod == "POST" {
                return (200, #"{"device":{"id":"new-device"},"token":"new-token"}"#)
            }
            return self.verifiedReply(request)
        }
        let store = makeStore()
        defer { store.signOut() }
        let oldTask = Task { await store.connect(rawURL: oldTarget) }
        try await waitUntil { gate.started }
        await store.connect(rawURL: newTarget + "?key=new-root")
        gate.release()
        await oldTask.value
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(store.baseURL, newTarget)
        XCTAssertEqual(settings.storedBaseURL(), newTarget)
        XCTAssertEqual(settings.token(for: newTarget), "new-token")
        store.signOut()
    }

    func testCancelStoredVerificationAndRootMigrationCannotRestoreCredentials() async throws {
        for delayMigration in [false, true] {
            let target = freshTarget()
            settings.setToken("saved-root", for: target)
            settings.setBaseURL(target)
            let gate = ResponseGate()
            ConnectionURLProtocol.handler = { request in
                if delayMigration && request.httpMethod == "POST" {
                    await gate.wait()
                    return (200, #"{"device":{"id":"device-123"},"token":"new-device"}"#)
                }
                if request.url!.path == "/v1/auth/check" {
                    if !delayMigration {
                        await gate.wait()
                    }
                    return (200, #"{"ok":true,"auth_kind":"root"}"#)
                }
                return self.verifiedReply(request)
            }
            let store = makeStore()
            defer { store.signOut() }
            try await waitUntil { gate.started }
            store.signOut()
            gate.release()
            try await Task.sleep(for: .milliseconds(150))
            assertSignedOut(store, target: target)
        }
    }

    func testSavedCredentialOpensAppAndStaysOpenOffline() async throws {
        let target = freshTarget()
        settings.setToken("saved-device", for: target)
        settings.setBaseURL(target)
        var offline = true
        var attempts = 0
        var registrations = 0
        ConnectionURLProtocol.handler = { request in
            attempts += 1
            if request.httpMethod == "POST" {
                registrations += 1
            }
            if offline {
                throw URLError(.notConnectedToInternet)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer saved-device")
            return self.verifiedReply(request)
        }
        let store = makeStore()
        defer { store.signOut() }
        XCTAssertEqual(store.status, .connected)
        XCTAssertNotNil(store.repository)
        try await waitUntil { attempts > 0 }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(store.status, .connected)
        XCTAssertNotNil(store.repository)
        XCTAssertEqual(settings.token(for: target), "saved-device")
        await store.connect(rawURL: target)
        guard case .failed = store.status else {
            return XCTFail("Connecting by hand while offline should fail")
        }
        XCTAssertEqual(settings.token(for: target), "saved-device")
        XCTAssertEqual(registrations, 0)
        offline = false
        await store.connect(rawURL: target)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(registrations, 0)
        store.signOut()
    }

    func testFreshApprovalSurvivesTemporaryVerificationFailure() async throws {
        let target = freshTarget()
        var unavailable = true
        var registrations = 0
        ConnectionURLProtocol.handler = { request in
            if request.httpMethod == "POST" {
                registrations += 1
                return (202, self.pending)
            }
            if request.url!.path.contains("pairing-requests/") {
                return (200, #"{"pairing":{"id":"pair-123","status":"approved"},"token":"approved-token"}"#)
            }
            if unavailable {
                return (503, #"{"error":"temporarily unavailable"}"#)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer approved-token")
            return self.verifiedReply(request)
        }
        let store = makeStore()
        defer { store.signOut() }
        await store.connect(rawURL: target)
        try await waitUntil {
            if case .failed = store.status {
                return true
            }
            return false
        }
        XCTAssertEqual(settings.token(for: target), "approved-token")
        XCTAssertEqual(settings.storedBaseURL(), target)
        XCTAssertNil(store.repository)
        unavailable = false
        await store.connect(rawURL: target)
        XCTAssertEqual(store.status, .connected)
        XCTAssertEqual(registrations, 1)
    }

    func testOnlyAuthRejectionClosesAppAndDeletesSavedCredential() async throws {
        for status in [401, 403, 500] {
            let target = freshTarget()
            settings.setToken("saved-device", for: target)
            settings.setBaseURL(target)
            var checked = false
            ConnectionURLProtocol.handler = { request in
                if request.url!.path == "/v1/auth/check" {
                    checked = true
                    return (status, #"{"error":"auth check failed"}"#)
                }
                return self.verifiedReply(request)
            }
            let store = makeStore()
            defer { store.signOut() }
            if status == 500 {
                try await waitUntil { checked }
                try await Task.sleep(for: .milliseconds(150))
                XCTAssertEqual(store.status, .connected)
                XCTAssertEqual(settings.token(for: target), "saved-device")
            } else {
                try await waitUntil {
                    if case .failed = store.status {
                        return true
                    }
                    return false
                }
                XCTAssertNil(store.repository)
                XCTAssertEqual(settings.token(for: target), "")
            }
            store.signOut()
        }
    }

    private func makeStore() -> ConnectionStore {
        ConnectionStore(settings: settings, identity: DeviceIdentity(), session: session)
    }

    private func freshTarget() -> String {
        let target = "https://\(UUID().uuidString.lowercased()).connection.invalid"
        targets.append(target)
        return target
    }

    private func verifiedReply(_ request: URLRequest) -> (Int, String) {
        if request.url!.path == "/health" {
            return (200, #"{"ok":true,"auth_required":true}"#)
        }
        return (200, #"{"ok":true,"auth_kind":"device"}"#)
    }

    private func assertSignedOut(_ store: ConnectionStore, target: String) {
        XCTAssertEqual(store.status, .unpaired)
        XCTAssertEqual(store.baseURL, "")
        XCTAssertNil(store.repository)
        XCTAssertNil(settings.storedBaseURL())
        XCTAssertTrue(settings.token(for: target).isEmpty)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Connection transition did not complete")
        throw URLError(.timedOut)
    }
}

@MainActor
private final class ResponseGate {
    private(set) var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private final class ConnectionURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, String))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                guard let handler = Self.handler, let url = request.url else {
                    throw URLError(.badURL)
                }
                let (status, body) = try await handler(request)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {}
}
