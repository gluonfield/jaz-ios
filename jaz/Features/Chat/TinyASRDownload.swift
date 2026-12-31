import Foundation

/// A partial file is never an installed model. Resume from its actual length,
/// using the pinned source URL rather than a potentially expired CDN redirect.
nonisolated struct TinyASRDownload: Sendable {
    enum State: Sendable {
        case downloading, waiting, retrying, verifying

        var label: String {
            switch self {
            case .downloading: "Downloading speech model"
            case .waiting: "Waiting for network"
            case .retrying: "Reconnecting…"
            case .verifying: "Verifying speech model…"
            }
        }
    }

    typealias Progress = @MainActor @Sendable (Int, State) -> Void

    let asset: TinyASRAsset
    let source: URL
    let target: URL
    var configuration: URLSessionConfiguration = makeConfiguration()

    var partial: URL { target.appendingPathExtension("\(asset.sha256).part") }

    static func makeConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.urlCache = nil
        return config
    }

    @concurrent
    func install(progress: @escaping Progress) async throws {
        if !FileManager.default.fileExists(atPath: partial.path) {
            try Data().write(to: partial)
        }
        let file = try FileHandle(forWritingTo: partial)
        defer { try? file.close() }
        if try file.seekToEnd() > UInt64(asset.bytes) { try reset(file) }
        var delay = 1
        while try file.offset() < UInt64(asset.bytes) {
            try Task.checkCancellation()
            let offset = Int(try file.offset())
            await progress(offset, .downloading)
            do {
                try await receive(into: file, offset: offset, progress: progress)
            } catch let error as URLError where Self.isInterruption(error) {
                let saved = Int(try file.offset())
                if saved == asset.bytes { break }
                if saved > offset { delay = 1 }
                await progress(saved, .retrying)
                try await Task.sleep(for: .seconds(delay))
                delay = min(30, delay * 2)
            }
        }

        try Task.checkCancellation()
        await progress(asset.bytes, .verifying)
        let compressed = try Data(contentsOf: partial, options: .mappedIfSafe)
        guard TinyASRModelStore.sha256Hex(compressed) == asset.sha256 else {
            try? FileManager.default.removeItem(at: partial)
            throw TinyASRModelError.checksumMismatch(asset.filename)
        }
        let model = try TinyASRModelStore.gunzip(compressed, name: asset.filename)
        try Task.checkCancellation()
        try model.write(to: target, options: .atomic)
        try? FileManager.default.removeItem(at: partial)
    }

    private static func isInterruption(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .callIsActive:
            true
        default: false
        }
    }

    private func reset(_ file: FileHandle) throws {
        try file.truncate(atOffset: 0)
        try file.seek(toOffset: 0)
    }

    private func receive(into file: FileHandle, offset: Int, progress: Progress) async throws {
        var request = URLRequest(url: source, timeoutInterval: configuration.timeoutIntervalForRequest)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }

        let delegate = ModelTransfer()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: request).resume()
        var received = offset
        var reported = offset
        for try await event in delegate.events.stream {
            try Task.checkCancellation()
            switch event {
            case .waiting:
                await progress(received, .waiting)
            case let .response(response):
                switch response.statusCode {
                case 200:
                    // A server that ignores Range sent a full copy, not a suffix.
                    try reset(file)
                    received = 0
                case 206 where response.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(asset.bytes - 1)/\(asset.bytes)":
                    break
                case 416 where offset > 0:
                    try reset(file)
                    return
                case 408, 502, 503, 504:
                    throw URLError(.timedOut)
                default:
                    throw TinyASRModelError.downloadFailed(asset.filename)
                }
                reported = received
                await progress(received, .downloading)
            case let .data(chunk):
                guard chunk.count <= asset.bytes - received else {
                    throw TinyASRModelError.downloadFailed(asset.filename)
                }
                try file.write(contentsOf: chunk)
                received += chunk.count
                if received - reported >= 65_536 {
                    reported = received
                    await progress(received, .downloading)
                }
            }
        }
        try Task.checkCancellation()
        // Don't repeatedly fetch a short, invalid HTTP 200 (e.g. a captive portal).
        guard received > offset else {
            try reset(file)
            throw TinyASRModelError.downloadFailed(asset.filename)
        }
        guard received == asset.bytes else { throw URLError(.networkConnectionLost) }
    }
}

/// Deliver whole network buffers in delegate order, not individual bytes on the UI thread.
private nonisolated final class ModelTransfer: NSObject, URLSessionDataDelegate {
    enum Event: Sendable {
        case waiting, response(HTTPURLResponse), data(Data)
    }

    let events = AsyncThrowingStream<Event, Error>.makeStream()

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        events.continuation.yield(.waiting)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else { return .cancel }
        events.continuation.yield(.response(http))
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        events.continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        events.continuation.finish(throwing: error)
    }
}
