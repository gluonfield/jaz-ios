import Foundation
import SwiftUI
import UIKit

/// The directory survives cold App Intents launches. Its scope changes when an
/// endpoint's credentials change so a shortcut can't retain a previous account's bot.
@MainActor
final class ShortcutBotCache {
    struct Entry: Codable, Equatable {
        let botID: String
        let name: String
        let isPrimary: Bool
        let avatars: [BotAvatar]
        var image: Data?
    }

    struct Directory: Codable {
        let scope: UUID
        var entries: [Entry]?
    }

    private let defaults: UserDefaults
    private let key = "jaz.shortcutBots"
    private var directories: [String: Directory]
    private var refreshedAt: [String: Date] = [:]
    private var images: [[BotAvatar]: Data] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        directories = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: Directory].self, from: $0) } ?? [:]
    }

    subscript(endpoint: String) -> Directory? {
        directories[endpoint]
    }

    func displayDirectory(for endpoint: String) -> Directory? {
        guard let directory = directories[endpoint], let entries = directory.entries else { return nil }
        let withImages = entries.map { entry in
            var entry = entry
            if entry.image == nil {
                entry.image = render(entry.avatars)
            }
            return entry
        }
        if entries != withImages {
            directories[endpoint] = Directory(scope: directory.scope, entries: withImages)
            persist()
        }
        return directories[endpoint]
    }

    func scope(for endpoint: String) -> UUID {
        if let directory = directories[endpoint] {
            return directory.scope
        }
        let scope = UUID()
        directories[endpoint] = Directory(scope: scope)
        persist()
        return scope
    }

    func remove(_ endpoint: String) {
        refreshedAt.removeValue(forKey: endpoint)
        if directories.removeValue(forKey: endpoint) != nil {
            persist()
        }
    }

    func needsRefresh(_ endpoint: String) -> Bool {
        refreshedAt[endpoint].map { Date.now.timeIntervalSince($0) > 60 } ?? true
    }

    func remember(_ bots: [Bot], for endpoint: String) {
        let scope = scope(for: endpoint)
        let previous = directories[endpoint]?.entries ?? []
        let previousByID = Dictionary(previous.map { ($0.botID, $0) }, uniquingKeysWith: { first, _ in first })
        let primary = BotDirectory.primary(in: bots)?.id
        var seen: Set<String> = []
        let entries = bots.compactMap { bot -> Entry? in
            guard seen.insert(bot.id).inserted else { return nil }
            let avatars = BotDirectory.avatars(for: bot, in: bots)
            let cached = previousByID[bot.id]
            let image = cached?.avatars == avatars ? cached?.image : nil
            return Entry(botID: bot.id, name: bot.name, isPrimary: bot.id == primary, avatars: avatars, image: image)
        }.sorted {
            if $0.isPrimary != $1.isPrimary {
                return $0.isPrimary
            }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.botID < $1.botID : order == .orderedAscending
        }
        refreshedAt[endpoint] = .now
        guard directories[endpoint]?.entries != entries else { return }
        directories[endpoint] = Directory(scope: scope, entries: entries)
        persist()
    }

    private func render(_ avatars: [BotAvatar]) -> Data? {
        if let image = images[avatars] { return image }
        let renderer = ImageRenderer(content: BotAvatarStack(avatars: avatars, size: 32))
        renderer.scale = 2
        guard let image = renderer.uiImage?.pngData() else { return nil }
        if images.count >= 128 {
            images.removeAll(keepingCapacity: true)
        }
        images[avatars] = image
        return image
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(directories), forKey: key)
    }
}
