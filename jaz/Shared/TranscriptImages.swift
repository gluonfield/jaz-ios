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
    case attachment(sessionID: String, attachmentID: String)
    case sessionFile(sessionID: String, path: String)
    case webImage(URL)
    case webSVG(String)
    case dataURI(String)

    var key: String {
        switch self {
        case let .attachment(sessionID, attachmentID):
            "attachment:\(sessionID):\(attachmentID)"
        case let .sessionFile(sessionID, path):
            "file:\(sessionID):\(path)"
        case let .webImage(url):
            "web:\(url.absoluteString)"
        case let .webSVG(address):
            "svg:\(address)"
        case let .dataURI(uri):
            "data:\(uri)"
        }
    }

    var requiresRepository: Bool {
        switch self {
        case .attachment, .sessionFile:
            true
        case .webImage, .webSVG, .dataURI:
            false
        }
    }

    var sessionFileSessionID: String? {
        if case let .sessionFile(sessionID, _) = self {
            return sessionID
        }
        return nil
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

/// Fetches transcript images once (authenticating backend files and same-origin
/// URLs, caching third-party web images separately) and keeps downsampled
/// bitmaps, so multi-megabyte photos never decode at full size and SwiftUI
/// view recreations share in-flight loads instead of cancelling and restarting.
@MainActor
final class TranscriptImageStore {
    static let shared = TranscriptImageStore()

    private struct InFlightLoad<Value: Sendable> {
        var token: UUID
        var task: Task<Value, Never>
    }

    private let images = NSCache<NSString, UIImage>()
    private let bytes = NSCache<NSString, NSData>()
    private let webSession: URLSession
    private var loads: [String: InFlightLoad<Data?>] = [:]
    private var inFlightImages: [String: InFlightLoad<UIImage?>] = [:]
    private var fileKeys: [String: Set<String>] = [:]

    init(webSession: URLSession? = nil) {
        images.totalCostLimit = 96 * 1_024 * 1_024
        bytes.totalCostLimit = 64 * 1_024 * 1_024
        self.webSession = webSession ?? Self.makeDefaultWebSession()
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

    /// Clears cached bytes, decoded bitmaps and any in-flight tasks for one
    /// source so an explicit user retry always performs a fresh fetch.
    func invalidate(source: TranscriptImageSource) {
        evict(sourceKey: source.key)
    }

    func forgetSessionFiles(sessionID: String) {
        for key in fileKeys.removeValue(forKey: sessionID) ?? [] {
            evict(sourceKey: key)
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
           loads[source.key] == nil {
            return nil
        }

        let cacheKey = imageKeyString(source, tier)
        if let existing = inFlightImages[cacheKey] {
            return await existing.task.value
        }

        if let sessionID = source.sessionFileSessionID {
            fileKeys[sessionID, default: []].insert(source.key)
        }

        let token = UUID()
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            let image = await self.draw(source, maxPixelSize: tier.rawValue, repository: repository)
            guard self.inFlightImages[cacheKey]?.token == token else {
                return image
            }
            self.inFlightImages.removeValue(forKey: cacheKey)
            if let image {
                let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                self.images.setObject(image, forKey: cacheKey as NSString, cost: cost)
            }
            return image
        }
        inFlightImages[cacheKey] = InFlightLoad(token: token, task: task)
        return await task.value
    }

    private func evict(sourceKey: String) {
        bytes.removeObject(forKey: sourceKey as NSString)
        if let load = loads.removeValue(forKey: sourceKey) {
            load.task.cancel()
        }
        for tier in TranscriptImageTier.allCases {
            let key = "\(sourceKey)@\(tier.rawValue)"
            images.removeObject(forKey: key as NSString)
            if let imageLoad = inFlightImages.removeValue(forKey: key) {
                imageLoad.task.cancel()
            }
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
        if let existing = loads[source.key] {
            return await existing.task.value
        }
        if source.requiresRepository, repository == nil {
            return nil
        }
        if let sessionID = source.sessionFileSessionID {
            fileKeys[sessionID, default: []].insert(source.key)
        }

        let key = source.key
        let token = UUID()
        let webSession = self.webSession
        let task = Task<Data?, Never> { [weak self] in
            let fetched: Data?
            switch source {
            case let .attachment(sessionID, attachmentID):
                fetched = try? await repository?.attachmentData(sessionID: sessionID, attachmentID: attachmentID)
            case let .sessionFile(sessionID, path):
                fetched = try? await repository?.sessionFileData(sessionID: sessionID, path: path)
            case let .webImage(url):
                if let repository, APIClient.sameOriginPath(for: url, baseURL: repository.baseURL) != nil {
                    fetched = try? await repository.authenticatedData(for: url)
                } else {
                    fetched = await Self.fetchPublicWebImage(url: url, session: webSession)
                }
            case .webSVG, .dataURI:
                fetched = nil
            }
            guard let self, self.loads[key]?.token == token else {
                return fetched
            }
            self.loads.removeValue(forKey: key)
            if let fetched, !fetched.isEmpty {
                self.bytes.setObject(fetched as NSData, forKey: key as NSString, cost: fetched.count)
                if let sessionID = source.sessionFileSessionID {
                    self.fileKeys[sessionID, default: []].insert(key)
                }
            }
            return fetched
        }
        loads[key] = InFlightLoad(token: token, task: task)
        return await task.value
    }

    private func imageKey(_ source: TranscriptImageSource, _ tier: TranscriptImageTier) -> NSString {
        imageKeyString(source, tier) as NSString
    }

    private func imageKeyString(_ source: TranscriptImageSource, _ tier: TranscriptImageTier) -> String {
        "\(source.key)@\(tier.rawValue)"
    }

    private func draw(_ source: TranscriptImageSource, maxPixelSize: Int, repository: (any SessionRepository)?) async -> UIImage? {
        if case let .webSVG(address) = source {
            return await Self.drawSVG(at: address, maxPixelSize: maxPixelSize)
        }
        guard let data = await data(for: source, repository: repository), !data.isEmpty else {
            return nil
        }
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

    private static func makeDefaultWebSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 24 * 1_024 * 1_024,
            diskCapacity: 100 * 1_024 * 1_024
        )
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 12
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }

    nonisolated private static func fetchPublicWebImage(url: URL, session: URLSession) async -> Data? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty
        else { return nil }
        return data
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
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return true
        }
        // JPEG: FF D8 FF
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return true
        }
        // GIF: GIF8
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return true
        }
        // WebP: RIFF....WEBP
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return true
        }
        // BMP: BM
        if bytes[0] == 0x42, bytes[1] == 0x4D {
            return true
        }
        // TIFF: II*\0 or MM\0*
        if bytes.count >= 4,
           (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00) ||
           (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) {
            return true
        }
        // HEIC/HEIF/AVIF (ISO BMFF): ....ftyp
        if bytes.count >= 8, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            return true
        }
        return false
    }
}

enum TranscriptImagePhase: Equatable {
    case loading
    case loaded(UIImage)
    case failed
}

/// Loads one transcript image through `TranscriptImageStore` and renders each
/// phase with tap-to-retry support. Cached bitmaps render on the first frame,
/// and SwiftUI re-renders share any in-flight fetch/decode instead of restarting.
struct TranscriptImageLoader<Content: View>: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptImageRefreshGeneration) private var refreshGeneration

    var source: TranscriptImageSource
    var tier: TranscriptImageTier
    var store: TranscriptImageStore
    @ViewBuilder var content: (TranscriptImagePhase, @escaping () -> Void) -> Content

    @State private var phase: TranscriptImagePhase
    @State private var loadedSource: TranscriptImageSource?
    @State private var retryAttempt = 0

    init(
        source: TranscriptImageSource,
        tier: TranscriptImageTier = .thumbnail,
        store: TranscriptImageStore = .shared,
        @ViewBuilder content: @escaping (TranscriptImagePhase, @escaping () -> Void) -> Content
    ) {
        self.source = source
        self.tier = tier
        self.store = store
        self.content = content
        if let cached = store.cachedImage(for: source, tier: tier) {
            _phase = State(initialValue: .loaded(cached))
            _loadedSource = State(initialValue: source)
        } else {
            _phase = State(initialValue: .loading)
            _loadedSource = State(initialValue: nil)
        }
    }

    private struct LoadKey: Hashable {
        var source: TranscriptImageSource
        var tier: TranscriptImageTier
        var baseURL: String
        var mode: ServerMode
        var connected: Bool
        var checking: Bool
        var sessionGeneration: Int
        var retryAttempt: Int
    }

    private var loadKey: LoadKey {
        LoadKey(
            source: source,
            tier: tier,
            baseURL: connection.baseURL,
            mode: connection.mode,
            connected: connection.repository != nil,
            checking: connection.status == .checking,
            sessionGeneration: source.sessionFileSessionID != nil ? refreshGeneration : 0,
            retryAttempt: retryAttempt
        )
    }

    var body: some View {
        content(phase, retry)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: phase)
            .task(id: loadKey) {
                if let cached = store.cachedImage(for: source, tier: tier) {
                    phase = .loaded(cached)
                    loadedSource = source
                    return
                }
                if loadedSource != source || phase == .failed {
                    phase = .loading
                    loadedSource = nil
                }
                if source.requiresRepository && connection.repository == nil && connection.status == .checking {
                    return
                }
                let image = await store.image(
                    for: source,
                    tier: tier,
                    repository: connection.repository
                )
                guard !Task.isCancelled else {
                    return
                }
                if let image {
                    phase = .loaded(image)
                    loadedSource = source
                } else {
                    phase = .failed
                    loadedSource = nil
                }
            }
    }

    private func retry() {
        store.invalidate(source: source)
        loadedSource = nil
        phase = .loading
        retryAttempt += 1
    }
}

/// Subtle, Reduce Motion aware loading shimmer surface for pending inline
/// images and attachment tiles. Pauses automatically when inactive or when
/// Reduce Motion is enabled.
struct ImageLoadingPlaceholderSurface: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        JazTheme.surface
            .overlay {
                if !reduceMotion && scenePhase == .active {
                    ImageSurfaceShimmer(colorScheme: colorScheme)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct ImageSurfaceShimmer: View {
    var colorScheme: ColorScheme

    private var highlight: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.06)
            : Color.white.opacity(0.45)
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let cycle: TimeInterval = 1.6
                let progress = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: cycle) / cycle
                let bandWidth = max(64, size.width * 0.55)
                let travel = size.width + bandWidth * 2
                let centerX = -bandWidth + CGFloat(progress) * travel
                let start = CGPoint(x: centerX - bandWidth / 2, y: size.height * 0.25)
                let end = CGPoint(x: centerX + bandWidth / 2, y: size.height * 0.75)
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: highlight, location: 0.5),
                            .init(color: .clear, location: 1),
                        ]),
                        startPoint: start,
                        endPoint: end
                    )
                )
            }
        }
    }
}

/// A square, cropped attachment tile. The photo fills an overlay so its
/// overflow never widens the tile's layout, hit area or accessibility frame.
struct TranscriptImageTile: View {
    var source: TranscriptImageSource
    var side: CGFloat
    var cornerRadius: CGFloat = JazTheme.radiusControl

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Color.clear
            .frame(width: side, height: side)
            .overlay { content }
            .clipShape(shape)
            .overlay(TranscriptImageOutline(cornerRadius: cornerRadius))
            .contentShape(shape)
    }

    private var content: some View {
        TranscriptImageLoader(source: source) { phase, _ in
            switch phase {
            case let .loaded(image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            case .loading:
                ImageLoadingPlaceholderSurface()
                    .overlay {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.ink3)
                    }
            case .failed:
                Rectangle()
                    .fill(JazTheme.surface)
                    .overlay {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.jazSystem(18, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
            }
        }
    }
}

/// Hairline outline that keeps light photos separated from the background.
struct TranscriptImageOutline: View {
    var cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder((colorScheme == .dark ? Color.white : Color.black).opacity(0.1), lineWidth: 1)
    }
}
