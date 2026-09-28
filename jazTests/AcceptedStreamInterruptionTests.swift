import XCTest
@testable import jaz

final class AcceptedStreamInterruptionTests: XCTestCase {
    func testPreservesUnderlyingNetworkMessage() {
        let underlying = URLError(.networkConnectionLost)
        let interruption = AcceptedStreamInterruption(underlying)

        XCTAssertEqual(interruption.localizedDescription, underlying.localizedDescription)
    }

    func testUsesFallbackForEmptyDescriptions() {
        let interruption = AcceptedStreamInterruption(EmptyLocalizedError())

        XCTAssertEqual(interruption.localizedDescription, "The live connection was interrupted.")
    }
}

private struct EmptyLocalizedError: LocalizedError {
    var errorDescription: String? { "" }
}
