import XCTest

@MainActor
final class StubBackendURLProtocolTests: XCTestCase {
    func testCancellingARequestCancelsItsBackendResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        let started = expectation(description: "Backend response started")
        let cancelled = expectation(description: "Backend response cancelled")
        let finished = expectation(description: "Backend response finished")
        var release: CheckedContinuation<Void, Never>?
        defer {
            release?.resume()
            transport.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }
        StubBackendURLProtocol.handler = { _ in
            defer {
                finished.fulfill()
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    release = continuation
                    started.fulfill()
                }
            } onCancel: {
                cancelled.fulfill()
            }
            throw URLError(.cancelled)
        }
        let request = Task {
            try await transport.data(from: URL(string: "https://response.invalid/work")!)
        }
        await fulfillment(of: [started], timeout: 3)
        request.cancel()
        _ = await request.result
        await fulfillment(of: [cancelled], timeout: 3)
        release?.resume()
        release = nil
        await fulfillment(of: [finished], timeout: 3)
    }
}
