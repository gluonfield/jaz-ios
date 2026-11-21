import ImageIO
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Session whose files and attachments transcript images resolve against.
    @Entry var transcriptSessionID: String?
}

/// Where a transcript image comes from: bytes on the paired backend, or an
/// SVG the web loads itself from a `data:` or `https:` URL.
nonisolated enum TranscriptImageSource: Hashable, Sendable {
    case attachment(sessionID: String, attachmentID: String)
    case sessionFile(sessionID: String, path: String)
    case webSVG(String)

    var key: String {
        switch self {
        case let .attachment(sessionID, attachmentID):
            "attachment:\(sessionID):\(attachmentID)"
        case let .sessionFile(sessionID, path):
            "file:\(sessionID):\(path)"
        case let .webSVG(address):
            "svg:\(address)"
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
nonisolated enum TranscriptImageTier: Int, Sendable {
    case thumbnail = 540
    case inline = 1_400
    case full = 2_400
}

/// Fetches transcript images once through the authenticated backend client and
/// keeps downsampled bitmaps, so multi-megabyte photos never decode at full size.
/// Attachments are immutable; agent-written session files are forgotten when a
/// thread is opened or refreshed so a rewritten plot is fetched again.
@MainActor
final class TranscriptImageStore {
    static let shared = TranscriptImageStore()

    private let images = NSCache<NSString, UIImage>()
    private let bytes = NSCache<NSString, NSData>()
    private var loads: [String: Task<Data?, Never>] = [:]
    private var fileKeys: [String: Set<String>] = [:]

    init() {
        images.totalCostLimit = 96 * 1_024 * 1_024
        bytes.totalCostLimit = 64 * 1_024 * 1_024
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

    func forgetSessionFiles(sessionID: String) {
        for key in fileKeys.removeValue(forKey: sessionID) ?? [] {
            bytes.removeObject(forKey: key as NSString)
            for tier in [TranscriptImageTier.thumbnail, .inline, .full] {
                images.removeObject(forKey: "\(key)@\(tier.rawValue)" as NSString)
            }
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
        let image = await draw(source, maxPixelSize: tier.rawValue, repository: repository)
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            images.setObject(image, forKey: imageKey(source, tier), cost: cost)
        }
        return image
    }

    private func data(for source: TranscriptImageSource, repository: (any SessionRepository)?) async -> Data? {
        if let cached = bytes.object(forKey: source.key as NSString) {
            return cached as Data
        }
        if let load = loads[source.key] {
            return await load.value
        }
        guard let repository else {
            return nil
        }
        let load = Task<Data?, Never> {
            switch source {
            case let .attachment(sessionID, attachmentID):
                return try? await repository.attachmentData(sessionID: sessionID, attachmentID: attachmentID)
            case let .sessionFile(sessionID, path):
                return try? await repository.sessionFileData(sessionID: sessionID, path: path)
            case .webSVG:
                return nil
            }
        }
        loads[source.key] = load
        let data = await load.value
        loads[source.key] = nil
        if let data {
            bytes.setObject(data as NSData, forKey: source.key as NSString, cost: data.count)
            if case let .sessionFile(sessionID, _) = source {
                fileKeys[sessionID, default: []].insert(source.key)
            }
        }
        return data
    }

    private func imageKey(_ source: TranscriptImageSource, _ tier: TranscriptImageTier) -> NSString {
        "\(source.key)@\(tier.rawValue)" as NSString
    }

    private func draw(_ source: TranscriptImageSource, maxPixelSize: Int, repository: (any SessionRepository)?) async -> UIImage? {
        if case let .webSVG(address) = source {
            return await Self.drawSVG(at: address, maxPixelSize: maxPixelSize)
        }
        guard let data = await data(for: source, repository: repository) else {
            return nil
        }
        if TranscriptImageKind.isSVG(data) {
            return await Self.drawSVG(at: "data:image/svg+xml;base64,\(data.base64EncodedString())", maxPixelSize: maxPixelSize)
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

    nonisolated static func downsample(_ data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options) else {
            return nil
        }
        return UIImage(cgImage: image)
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

    /// SVG is text, so its opening tag is within reach of the start.
    static func isSVG(_ data: Data) -> Bool {
        String(decoding: data.prefix(4_096), as: UTF8.self).range(of: "<svg", options: .caseInsensitive) != nil
    }
}

enum TranscriptImagePhase: Equatable {
    case loading
    case loaded(UIImage)
    case failed
}

/// Loads one transcript image through the paired backend and renders each
/// phase, like `AsyncImage`. Cached bitmaps render on the first frame, and a
/// load that failed for lack of a connection retries once one exists.
struct TranscriptImageLoader<Content: View>: View {
    @Environment(ConnectionStore.self) private var connection

    var source: TranscriptImageSource
    var tier: TranscriptImageTier
    @ViewBuilder var content: (TranscriptImagePhase) -> Content

    @State private var phase: TranscriptImagePhase

    init(
        source: TranscriptImageSource,
        tier: TranscriptImageTier = .thumbnail,
        @ViewBuilder content: @escaping (TranscriptImagePhase) -> Content
    ) {
        self.source = source
        self.tier = tier
        self.content = content
        _phase = State(initialValue: TranscriptImageStore.shared.cachedImage(for: source, tier: tier)
            .map(TranscriptImagePhase.loaded) ?? .loading)
    }

    private struct LoadKey: Hashable {
        var source: TranscriptImageSource
        var connected: Bool
    }

    var body: some View {
        content(phase)
            .animation(.easeOut(duration: 0.18), value: phase)
            .task(id: LoadKey(source: source, connected: connection.repository != nil)) {
                if let cached = TranscriptImageStore.shared.cachedImage(for: source, tier: tier) {
                    phase = .loaded(cached)
                    return
                }
                if case .failed = phase {
                    phase = .loading
                }
                let image = await TranscriptImageStore.shared.image(
                    for: source,
                    tier: tier,
                    repository: connection.repository
                )
                guard !Task.isCancelled else {
                    return
                }
                phase = image.map(TranscriptImagePhase.loaded) ?? .failed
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
        TranscriptImageLoader(source: source) { phase in
            switch phase {
            case let .loaded(image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            case .loading:
                Rectangle()
                    .fill(JazTheme.surface)
            case .failed:
                Rectangle()
                    .fill(JazTheme.surface)
                    .overlay {
                        Image(systemName: "photo")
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
