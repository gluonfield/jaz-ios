import ImageIO
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Session whose files and attachments transcript images resolve against.
    @Entry var transcriptSessionID: String?
    /// Scoped refresh counter incremented on explicit pull-to-refresh or
    /// updated thread loads so mounted inline images re-fetch without global observation churn.
    @Entry var transcriptImageRefreshGeneration: Int = 0
}

/// Where a transcript image comes from: bytes on the paired backend, an
/// HTTP(S) web image (authenticated automatically when same-origin with the
/// backend), an inline `data:` URI, or an SVG drawn via `WebImageRasterizer`.
nonisolated enum TranscriptImageSource: Hashable, Sendable {
    case attachment(sessionID: String, attachmentID: String, uri: String? = nil)
    case sessionFile(sessionID: String, path: String)
    case webImage(URL, sessionID: String? = nil)
    case webSVG(String)
    case dataURI(String)

    var key: String {
        switch self {
        case let .attachment(sessionID, attachmentID, _):
            "attachment:\(sessionID):\(attachmentID)"
        case let .sessionFile(sessionID, path):
            "file:\(sessionID):\(path)"
        case let .webImage(url, _):
            "web:\(url.absoluteString)"
        case let .webSVG(address):
            "svg:\(address)"
        case let .dataURI(uri):
            "data:\(uri)"
        }
    }

    /// Keep the encoded path and query intact until the repository can
    /// resolve a backend-relative image against the active connection.
    static func imageURL(_ value: String) -> URL? {
        if value.hasPrefix("//") { return URL(string: "https:" + value) }
        if value.hasPrefix("/v1/") { return URL(string: value) }
        if value.hasPrefix("v1/") { return URL(string: "/" + value) }
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    var requiresRepository: Bool {
        switch self {
        case .attachment, .sessionFile:
            true
        case let .webImage(url, _):
            url.scheme == nil
        case .webSVG, .dataURI:
            false
        }
    }

    var sessionFileSessionID: String? {
        switch self {
        case let .sessionFile(sessionID, _): sessionID
        case let .webImage(url, sessionID) where url.path.hasPrefix("/v1/"): sessionID
        default: nil
        }
    }

    /// True when loading this source depends on the paired backend's auth/repository
    /// (attachments, session files, or same-origin backend image URLs).
    func requiresConnection(baseURL: String) -> Bool {
        switch self {
        case .attachment, .sessionFile:
            true
        case let .webImage(url, _):
            url.scheme == nil || (!baseURL.isEmpty && APIClient.sameOriginPath(for: url, baseURL: baseURL) != nil)
        case .webSVG, .dataURI:
            false
        }
    }
}

struct TranscriptViewerImage: Identifiable {
    var source: TranscriptImageSource
    var name: String
    var size: Int?

    var id: String { source.key }
}

/// Decoded sizes a transcript image is kept at: thumbnails for attachment
/// tiles, inline images across the transcript column, and the full-screen viewer.
nonisolated enum TranscriptImageTier: Int, CaseIterable, Sendable {
    case thumbnail = 540
    case inline = 1_400
    case full = 2_400
}

/// Deduplicates in-flight `@MainActor` async loads by key using unstructured
/// tasks so cancelling one caller never aborts a shared load for another waiter,
/// failed tasks always clean up via `defer`, and invalidated tasks cannot commit
/// stale results.
@MainActor
private final class MainActorCoalescer<Value: Sendable> {
    private struct Entry {
        var token: UUID
        var task: Task<Value?, Never>
    }

    private var entries: [String: Entry] = [:]

    func hasActiveLoad(for key: String) -> Bool {
        entries[key] != nil
    }

    func run(
        key: String,
        operation: @escaping @MainActor () async -> Value?,
        onSuccess: @escaping @MainActor (Value) -> Void
    ) async -> Value? {
        if let existing = entries[key] {
            return await existing.task.value
        }
        let token = UUID()
        let task = Task<Value?, Never> { [weak self] in
            defer {
                if let self, self.entries[key]?.token == token {
                    self.entries.removeValue(forKey: key)
                }
            }
            let value = await operation()
            guard let self, self.entries[key]?.token == token else {
                return nil
            }
            if let value {
                onSuccess(value)
            }
            return value
        }
        entries[key] = Entry(token: token, task: task)
        return await task.value
    }

    func invalidate(key: String) {
        if let entry = entries.removeValue(forKey: key) {
            entry.task.cancel()
        }
    }

    func cancelAll() {
        let active = entries.values
        entries.removeAll()
        for entry in active {
            entry.task.cancel()
        }
    }
}

/// Fetches transcript images once (authenticating backend files and same-origin
/// URLs, caching third-party web images separately) and keeps downsampled
/// bitmaps, so multi-megabyte photos never decode at full size and SwiftUI
/// view recreations share in-flight loads instead of cancelling and restarting.
@MainActor
final class TranscriptImageStore {
    static let shared = TranscriptImageStore()

    private let images = NSCache<NSString, UIImage>()
    private let bytes = NSCache<NSString, NSData>()
    private let publicWebImage: PublicWebImageRequest
    private let dataLoads = MainActorCoalescer<Data>()
    private let imageLoads = MainActorCoalescer<UIImage>()
    private var fileKeys: [String: Set<String>] = [:]

    init(publicWebImage: PublicWebImageRequest = PublicWebImageRequest()) {
        images.totalCostLimit = 64 * 1_024 * 1_024
        bytes.totalCostLimit = 32 * 1_024 * 1_024
        self.publicWebImage = publicWebImage
    }

    func reset() {
        dataLoads.cancelAll()
        imageLoads.cancelAll()
        fileKeys.removeAll()
        bytes.removeAllObjects()
        images.removeAllObjects()
    }

    func cachedImage(for source: TranscriptImageSource, tier: TranscriptImageTier) -> UIImage? {
        images.object(forKey: imageKey(source, tier))
    }

    /// Makes bytes already on the device (a just-uploaded photo) available
    /// without a round trip.
    func seed(_ data: Data, for source: TranscriptImageSource) {
        bytes.setObject(data as NSData, forKey: source.key as NSString, cost: data.count)
    }

    /// Keeps a just-uploaded photo so its message renders before the backend
    /// has served it once.
    func seedUpload(_ upload: AttachmentUpload, as attachmentID: String, sessionID: String) {
        guard TranscriptImageKind.isImage(name: upload.name, mimeType: upload.mimeType) else {
            return
        }
        seed(upload.data, for: .attachment(sessionID: sessionID, attachmentID: attachmentID))
    }

    /// Evicts cached bytes and decoded bitmaps for one source without aborting
    /// an active retry started by another view showing the same image.
    func invalidateCached(source: TranscriptImageSource) {
        bytes.removeObject(forKey: source.key as NSString)
        for tier in TranscriptImageTier.allCases {
            images.removeObject(forKey: imageKey(source, tier))
        }
    }

    func forgetSessionFiles(sessionID: String) {
        for key in fileKeys.removeValue(forKey: sessionID) ?? [] {
            evictAndCancel(sourceKey: key)
        }
    }

    func image(
        for source: TranscriptImageSource,
        tier: TranscriptImageTier,
        repository: (any SessionRepository)?
    ) async -> UIImage? {
        if let cached = cachedImage(for: source, tier: tier) {
            return cached
        }
        if source.requiresRepository,
           repository == nil,
           bytes.object(forKey: source.key as NSString) == nil,
           !dataLoads.hasActiveLoad(for: source.key) {
            return nil
        }

        if let sessionID = source.sessionFileSessionID {
            fileKeys[sessionID, default: []].insert(source.key)
        }

        let cacheKey = imageKeyString(source, tier)
        return await imageLoads.run(key: cacheKey) { [weak self] in
            guard let self else { return nil }
            let rendered = await self.draw(source, maxPixelSize: tier.rawValue, repository: repository)
            if rendered == nil && !Task.isCancelled {
                // Never leave undecodable/corrupt bytes cached for subsequent retries.
                self.bytes.removeObject(forKey: source.key as NSString)
            }
            return rendered
        } onSuccess: { [weak self] image in
            guard let self else { return }
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            self.images.setObject(image, forKey: cacheKey as NSString, cost: cost)
        }
    }

    private func evictAndCancel(sourceKey: String) {
        bytes.removeObject(forKey: sourceKey as NSString)
        dataLoads.invalidate(key: sourceKey)
        for tier in TranscriptImageTier.allCases {
            let key = "\(sourceKey)@\(tier.rawValue)"
            images.removeObject(forKey: key as NSString)
            imageLoads.invalidate(key: key)
        }
    }

    private func data(for source: TranscriptImageSource, repository: (any SessionRepository)?) async -> Data? {
        if let cached = bytes.object(forKey: source.key as NSString) {
            return cached as Data
        }
        if case let .dataURI(uri) = source {
            return await Task.detached(priority: .userInitiated) {
                Self.decodeDataURI(uri)
            }.value
        }
        if source.requiresRepository, repository == nil, !dataLoads.hasActiveLoad(for: source.key) {
            return nil
        }
        if let sessionID = source.sessionFileSessionID {
            fileKeys[sessionID, default: []].insert(source.key)
        }

        let key = source.key
        let publicWebImage = self.publicWebImage
        return await dataLoads.run(key: key) {
            let fetched: Data?
            switch source {
            case let .attachment(sessionID, attachmentID, uri):
                fetched = try? await repository?.attachmentData(sessionID: sessionID, attachmentID: attachmentID, uri: uri)
            case let .sessionFile(sessionID, path):
                fetched = try? await repository?.sessionFileData(sessionID: sessionID, path: path)
            case let .webImage(address, _):
                let url: URL
                if address.scheme == nil {
                    guard let resolved = try? repository?.client.makeURL(address.absoluteString) else { return nil }
                    url = resolved
                } else {
                    url = address
                }
                if let repository, let path = APIClient.sameOriginPath(for: url, baseURL: repository.baseURL) {
                    guard Self.isBackendImagePath(path) else { return nil }
                    fetched = try? await repository.authenticatedData(for: url)
                } else {
                    fetched = await publicWebImage.fetch(url)
                }
            case .webSVG, .dataURI:
                fetched = nil
            }
            guard let fetched, !fetched.isEmpty else { return nil }
            return fetched
        } onSuccess: { [weak self] fetched in
            guard let self else { return }
            self.bytes.setObject(fetched as NSData, forKey: key as NSString, cost: fetched.count)
            if let sessionID = source.sessionFileSessionID {
                self.fileKeys[sessionID, default: []].insert(key)
            }
        }
    }

    private func imageKey(_ source: TranscriptImageSource, _ tier: TranscriptImageTier) -> NSString {
        imageKeyString(source, tier) as NSString
    }

    private func imageKeyString(_ source: TranscriptImageSource, _ tier: TranscriptImageTier) -> String {
        "\(source.key)@\(tier.rawValue)"
    }

    private func draw(_ source: TranscriptImageSource, maxPixelSize: Int, repository: (any SessionRepository)?) async -> UIImage? {
        if case let .webSVG(address) = source {
            guard address.lowercased().hasPrefix("data:image/svg+xml") else { return nil }
            return await Self.drawSVG(at: address, maxPixelSize: maxPixelSize)
        }
        guard let data = await data(for: source, repository: repository), !data.isEmpty else {
            return nil
        }
        return await Self.decode(data, maxPixelSize: maxPixelSize)
    }

    static func decode(_ data: Data, maxPixelSize: Int = TranscriptImageTier.full.rawValue) async -> UIImage? {
        if TranscriptImageKind.isSVG(data) {
            let encodedURI = await Task.detached(priority: .userInitiated) {
                "data:image/svg+xml;base64,\(data.base64EncodedString())"
            }.value
            return await Self.drawSVG(at: encodedURI, maxPixelSize: maxPixelSize)
        }
        return await Task.detached(priority: .userInitiated) {
            Self.downsample(data, maxPixelSize: maxPixelSize)
        }.value
    }

    /// An SVG has no pixels of its own, so it is drawn as large as its tier
    /// keeps a photo, in its own proportions.
    private static func drawSVG(at address: String, maxPixelSize: Int) async -> UIImage? {
        await WebImageRasterizer.shared.image(source: address, scale: 1) { natural in
            let ratio = CGFloat(maxPixelSize) / max(natural.width, natural.height)
            return CGSize(width: (natural.width * ratio).rounded(), height: (natural.height * ratio).rounded())
        }
    }

    private static func isBackendImagePath(_ pathAndQuery: String) -> Bool {
        guard let path = pathAndQuery.split(separator: "?", maxSplits: 1).first?.removingPercentEncoding,
              !path.contains("\\"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return false }
        return path == "/v1/org/icon"
            || path.wholeMatch(of: #/\/v1/sessions/[^/]+/(file|attachments/[^/]+|assets/.+)/#) != nil
            || path.wholeMatch(of: #/\/v1/runs/[^/]+/files/.+/#) != nil
            || path.wholeMatch(of: #/\/v1/(spaces/[^/]+|bots/[^/]+/project)/files/content/#) != nil
    }

    nonisolated static func decodeDataURI(_ uri: String) -> Data? {
        guard uri.lowercased().hasPrefix("data:"),
              let comma = uri.firstIndex(of: ",")
        else { return nil }
        let header = uri[uri.index(uri.startIndex, offsetBy: 5)..<comma].lowercased()
        let payload = String(uri[uri.index(after: comma)...])
        if header.contains(";base64") {
            return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        }
        guard let decoded = payload.removingPercentEncoding else { return nil }
        return Data(decoded.utf8)
    }

    nonisolated static func downsample(_ data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let imageSource = CGImageSourceCreateWithData(data as CFData, sourceOptions) {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ] as CFDictionary
            if let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options) {
                return UIImage(cgImage: image)
            }
        }
        return UIImage(data: data)
    }
}

nonisolated enum TranscriptImageKind {
    /// Raster formats ImageIO decodes. An SVG attachment stays a file chip;
    /// markdown draws an SVG image through the web.
    private static let extensions: Set<String> = [
        "avif", "bmp", "gif", "heic", "heif", "jpeg", "jpg", "png", "tif", "tiff", "webp",
    ]

    static func isImage(name: String?, mimeType: String?) -> Bool {
        let type = (mimeType ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if type.hasPrefix("image/") {
            return !type.hasPrefix("image/svg")
        }
        return hasImageExtension(name)
    }

    static func hasImageExtension(_ name: String?) -> Bool {
        extensions.contains(((name ?? "") as NSString).pathExtension.lowercased())
    }

    static func hasSVGExtension(_ name: String?) -> Bool {
        ((name ?? "") as NSString).pathExtension.lowercased() == "svg"
    }

    /// Detects SVG markup while rejecting binary raster formats (such as PNG or
    /// JPEG files that happen to mention `<svg` inside EXIF/XMP metadata).
    static func isSVG(_ data: Data) -> Bool {
        guard !hasBinaryRasterHeader(data) else { return false }
        let prefix = String(decoding: data.prefix(4_096), as: UTF8.self)
        let stripped = prefix
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard stripped.hasPrefix("<") else { return false }
        return stripped.range(of: "<svg", options: .caseInsensitive) != nil
    }

    private static func hasBinaryRasterHeader(_ data: Data) -> Bool {
        let bytes = Array(data.prefix(12))
        guard bytes.count >= 2 else { return false }
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return true
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return true
        }
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return true
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return true
        }
        if bytes[0] == 0x42, bytes[1] == 0x4D {
            return true
        }
        if bytes.count >= 4,
           (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00) ||
           (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) {
            return true
        }
        if bytes.count >= 8, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            return true
        }
        return false
    }
}
