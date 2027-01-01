import Foundation

/// The server groups workers and attaches each open form to its thread.
/// Questions with no single worker remain on the bot itself.
nonisolated struct BotThreadPage: Decodable, Equatable, Sendable {
    let threads: [BotThreadRow]
    let questions: [SessionEvent]?
    let more: Bool?
}

nonisolated struct BotThreadRow: Decodable, Identifiable, Equatable, Sendable {
    enum Section: String, Decodable, CaseIterable {
        case waiting, working, resolved, stopped

        var title: String {
            switch self {
            case .waiting: "Waiting on you"
            case .working: "Working"
            case .resolved: "Resolved"
            case .stopped: "Stopped"
            }
        }
    }

    let id: String
    let title: String
    let description: String?
    let updatedAt: String
    let section: Section
    let reviewing: Bool?
    let questions: [SessionEvent]?

    enum CodingKeys: String, CodingKey {
        case id, title, description, section, reviewing, questions
        case updatedAt = "updated_at"
    }
}

/// /artifacts lists only published artifact apps and presented widgets.
/// A saved app takes the place of its widget, even across page boundaries.
nonisolated struct BotArtifactPage: Decodable, Sendable {
    let items: [BotArtifact]
    let next: String?

    func following(_ earlier: [BotArtifact]) -> Self {
        var merged: [BotArtifact] = []
        var positions: [String: Int] = [:]
        for item in earlier + items {
            let key = item.sourceKey?.nilIfEmpty ?? item.widget?.sourceKey ?? item.id
            if let index = positions[key] {
                if merged[index].widget != nil && item.widget == nil {
                    merged[index] = item
                }
            } else {
                positions[key] = merged.count
                merged.append(item)
            }
        }
        return Self(items: merged, next: next)
    }
}

nonisolated struct BotArtifact: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let updatedAt: String
    let sourceKey: String?
    let widget: ArtifactEvent?

    func previewSource(botID: String) -> AppContentSource {
        // Widget ids are sequence numbers local to a single bot.
        let key = widget == nil ? id : "\(botID):\(id)"
        return AppContentSource(id: key, contentKey: .updatedAt(updatedAt))
    }

    enum CodingKeys: String, CodingKey {
        case id, title, widget
        case updatedAt = "updated_at"
        case sourceKey = "source_key"
    }
}
