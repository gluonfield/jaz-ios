import Foundation
@testable import jaz

struct StubError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

@MainActor
final class StubDictationEngine: ComposerDictationEngine {
    var prepareError: Error?
    var startCaptureError: Error?
    var finalizeError: Error?
    var autoFinishOnFinalize = true
    var onStopCapture: (@MainActor () -> Void)?
    var onPrepare: (@MainActor () async throws -> Void)?
    var onFinalize: (@MainActor (StubDictationEngine) -> Void)?

    private(set) var stopCaptureCalls = 0
    private(set) var finalizeCalls = 0
    private(set) var cancelCalls = 0

    private var continuation: AsyncThrowingStream<ComposerDictationFragment, Error>.Continuation?
    private var captureInterruptedHandler: (@MainActor (Error?) -> Void)?

    func prepare(
        onPhaseChange: @escaping @MainActor (ComposerDictation.Phase) -> Void
    ) async throws -> AsyncThrowingStream<ComposerDictationFragment, Error> {
        if let onPrepare {
            try await onPrepare()
        }
        if let prepareError {
            throw prepareError
        }
        return AsyncThrowingStream { continuation in
            self.continuation = continuation
        }
    }

    func startCapture(
        onLevel: @escaping @MainActor (Double) -> Void,
        onCaptureInterrupted: @escaping @MainActor (Error?) -> Void
    ) async throws {
        if let startCaptureError {
            throw startCaptureError
        }
        captureInterruptedHandler = onCaptureInterrupted
    }

    func stopCapture() {
        stopCaptureCalls += 1
        onStopCapture?()
    }

    func finalize() async throws {
        finalizeCalls += 1
        if let finalizeError {
            throw finalizeError
        }
        if let onFinalize {
            onFinalize(self)
        } else if autoFinishOnFinalize {
            finishStream()
        }
    }

    func cancel() async {
        cancelCalls += 1
        finishStream()
    }

    func emit(_ text: String, isFinal: Bool) {
        continuation?.yield(ComposerDictationFragment(text: text, isFinal: isFinal))
    }

    func finishStream(throwing error: Error? = nil) {
        if let error {
            continuation?.finish(throwing: error)
        } else {
            continuation?.finish()
        }
        continuation = nil
    }

    func triggerCaptureInterruption(_ error: Error?) {
        captureInterruptedHandler?(error)
    }
}
