import CryptoKit
import UIKit

/// Draws server-published icons (SVG data URLs included, which UIKit can't
/// decode) as template images. Drawn icons are kept on disk, so later
/// launches need no web view.
@MainActor
final class MCPAppIconRenderer {
    static let shared = MCPAppIconRenderer()

    private let directory = URL.cachesDirectory.appending(path: "mcp-app-icons")
    private var images: [String: UIImage] = [:]
    private var queue: Task<Void, Never>?

    /// The icon as drawn before, from memory or disk.
    func storedImage(for icon: String, side: CGFloat) -> UIImage? {
        let key = "\(side)|\(icon)"
        if let image = images[key] {
            return image
        }
        let scale = UIGraphicsImageRendererFormat.preferred().scale
        guard let data = try? Data(contentsOf: file(for: key)),
              let image = UIImage(data: data, scale: scale)?.withRenderingMode(.alwaysTemplate) else {
            return nil
        }
        images[key] = image
        return image
    }

    func image(for icon: String, side: CGFloat) async -> UIImage? {
        let key = "\(side)|\(icon)"
        if let image = storedImage(for: icon, side: side) {
            return image
        }
        let previous = queue
        let job = Task { () -> UIImage? in
            await previous?.value
            if let image = images[key] {
                return image
            }
            let image = await render(icon, side: side)
            images[key] = image
            if let data = image?.pngData() {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file(for: key), options: .atomic)
            }
            return image
        }
        queue = Task { _ = await job.value }
        return await job.value
    }

    private func file(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(digest).png")
    }

    private func render(_ icon: String, side: CGFloat) async -> UIImage? {
        guard icon.hasPrefix("data:image/") || icon.hasPrefix("https://") else { return nil }
        let size = CGSize(width: side, height: side)
        let scale = UIGraphicsImageRendererFormat.preferred().scale
        let image = await WebImageRasterizer.shared.image(source: icon, scale: scale) { _ in size }
        return image?.withRenderingMode(.alwaysTemplate)
    }
}
