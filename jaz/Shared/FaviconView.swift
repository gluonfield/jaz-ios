import SwiftUI
import UIKit

/// Website identity shared by transcript links and web tool results.
struct FaviconView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: UIImage?

    var url: URL?
    var size: CGFloat = 14

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: LinkIconStyle.cornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: LinkIconStyle.cornerRadius)
                            .strokeBorder(
                                (colorScheme == .dark ? Color.white : .black).opacity(LinkIconStyle.borderOpacity),
                                lineWidth: 1
                            )
                    }
            } else {
                Image(systemName: "globe")
                    .font(.system(size: size * LinkIconStyle.symbolScale))
                    .foregroundStyle(JazTheme.ink3)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: url.flatMap(FaviconSource.host)) {
            image = nil
            guard let url else {
                return
            }
            let loaded = await FaviconCache.shared.image(for: url)
            guard !Task.isCancelled else {
                return
            }
            image = loaded
        }
    }
}

enum FaviconSource {
    nonisolated static func host(for url: URL) -> String? {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        return host
    }

    static func imageURL(forHost host: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/s2/favicons")
        components?.queryItems = [
            URLQueryItem(name: "domain", value: host),
            URLQueryItem(name: "sz", value: "64"),
        ]
        return components?.url
    }
}

@MainActor
final class FaviconCache {
    static let shared = FaviconCache()

    private final class Entry: NSObject {
        let image: UIImage?

        init(image: UIImage?) {
            self.image = image
        }
    }

    private let entries = NSCache<NSString, Entry>()
    private var pending: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
        entries.countLimit = 256
    }

    /// The site's favicon if it has been fetched: `nil` while it has not,
    /// `.some(nil)` when the site has none.
    func cachedImage(for url: URL) -> UIImage?? {
        guard let host = FaviconSource.host(for: url),
              let entry = entries.object(forKey: host as NSString) else {
            return nil
        }
        return .some(entry.image)
    }

    func image(for url: URL) async -> UIImage? {
        guard let host = FaviconSource.host(for: url),
              let imageURL = FaviconSource.imageURL(forHost: host) else {
            return nil
        }
        if let cached = entries.object(forKey: host as NSString) {
            return cached.image
        }
        if let request = pending[host] {
            return await request.value
        }
        let request = Task { [session] () -> UIImage? in
            do {
                let request = URLRequest(url: imageURL, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode) else {
                    return nil
                }
                return UIImage(data: data)
            } catch {
                return nil
            }
        }
        pending[host] = request
        let image = await request.value
        entries.setObject(Entry(image: image), forKey: host as NSString)
        pending[host] = nil
        return image
    }
}
