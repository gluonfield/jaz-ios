import Foundation
import SwiftUI
import UIKit

/// Persists the bot directory and the credential scope used by saved shortcuts.
@MainActor
final class ShortcutBotCache {
    struct Entry: Codable, Equatable {
        let botID: String
        let name: String
        let isPrimary: Bool
        var isGroup: Bool?
        let avatars: [BotAvatar]
        var image: Data?
    }

    struct Directory: Codable {
        let scope: UUID
        let isAnonymous: Bool
        var entries: [Entry] = []
    }

    private let defaults: UserDefaults
    private let key = "jaz.shortcutBots"
    private lazy var directories: [String: Directory] = defaults.data(forKey: key)
        .flatMap { try? JSONDecoder().decode([String: Directory].self, from: $0) } ?? [:]
    private var refreshedAt: [String: Date] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    subscript(endpoint: String) -> Directory? {
        directories[endpoint]
    }

    func displayDirectory(for endpoint: String) -> Directory? {
        guard var directory = directories[endpoint] else { return nil }
        var rendered = false
        for index in directory.entries.indices where directory.entries[index].image == nil {
            let renderer = ImageRenderer(content: BotAvatarStack(avatars: directory.entries[index].avatars, size: 32).environment(\.deviceTilt, .level))
            renderer.scale = 2
            if let image = renderer.uiImage?.pngData() {
                directory.entries[index].image = image
                rendered = true
            }
        }
        if rendered {
            directories[endpoint] = directory
            persist()
        }
        return directory
    }

    func scope(for endpoint: String, anonymous: Bool) -> UUID {
        if let directory = directories[endpoint], directory.isAnonymous == anonymous {
            return directory.scope
        }
        let directory = Directory(scope: UUID(), isAnonymous: anonymous)
        directories[endpoint] = directory
        refreshedAt.removeValue(forKey: endpoint)
        persist()
        return directory.scope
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

    func remember(_ bots: [Bot], for endpoint: String, anonymous: Bool) {
        _ = scope(for: endpoint, anonymous: anonymous)
        guard var directory = directories[endpoint] else { return }
        let previous = Dictionary(uniqueKeysWithValues: directory.entries.map { ($0.botID, $0) })
        let primary = BotDirectory.primary(in: bots)?.id
        var seen: Set<String> = []
        let entries = bots.compactMap { bot -> Entry? in
            guard seen.insert(bot.id).inserted else { return nil }
            let avatars = BotDirectory.avatars(for: bot, in: bots)
            let cached = previous[bot.id]
            let image = cached?.avatars == avatars ? cached?.image : nil
            return Entry(botID: bot.id, name: bot.name, isPrimary: bot.id == primary, isGroup: bot.isGroup, avatars: avatars, image: image)
        }.sorted {
            if $0.isPrimary != $1.isPrimary {
                return $0.isPrimary
            }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.botID < $1.botID : order == .orderedAscending
        }
        refreshedAt[endpoint] = .now
        guard directory.entries != entries else { return }
        directory.entries = entries
        directories[endpoint] = directory
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(directories), forKey: key)
    }
}
