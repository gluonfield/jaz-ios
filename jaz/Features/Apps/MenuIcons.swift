import Observation
import UIKit

/// The icons of a menu's items. A menu cannot draw an icon as it loads, so
/// each is drawn ahead and an item without one yet shows a stand-in.
@MainActor
@Observable
final class MenuIcons {
    private var images: [String: UIImage] = [:]
    @ObservationIgnored private var drawing: Task<Void, Never>?

    subscript(id: String) -> UIImage? {
        images[id]
    }

    /// Draws each item's icon, a data URL, under the item's id; an item that
    /// publishes none keeps its stand-in.
    func draw(_ items: [(id: String, icon: String?)]) {
        let icons = Dictionary(items.compactMap { item in item.icon.map { (item.id, $0) } }) { first, _ in first }
        let renderer = MCPAppIconRenderer.shared
        var drawn: [String: UIImage] = [:]
        for (id, icon) in icons {
            drawn[id] = renderer.storedImage(for: icon, side: 20)
        }
        images = drawn
        drawing?.cancel()
        let missing = icons.keys.filter { drawn[$0] == nil }.sorted()
        guard !missing.isEmpty else { return }
        drawing = Task { [drawn] in
            // Drawing a new icon starts WebKit, whose processes hold the main
            // thread while they launch. The menu shows stand-ins until the app
            // has finished opening.
            try? await Task.sleep(for: .seconds(3))
            var drawn = drawn
            for id in missing {
                guard !Task.isCancelled else { return }
                if let icon = icons[id], let image = await renderer.image(for: icon, side: 20) {
                    drawn[id] = image
                }
            }
            guard !Task.isCancelled else { return }
            images = drawn
        }
    }

    func reset() {
        drawing?.cancel()
        drawing = nil
        images = [:]
    }
}
