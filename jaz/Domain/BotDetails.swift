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
nonisolated struct BotArtifactPage: Decodable, Sendable {
    let items: [BotArtifact]
    let next: String?
}

/// Index each page once. A saved app replaces its widget in place even
/// when they arrive on different pages.
nonisolated struct BotArtifactFeed {
    private(set) var items: [BotArtifact] = []
    private(set) var next: String?
    private var positions: [String: Int] = [:]

    init(_ page: BotArtifactPage) {
        append(page)
    }

    mutating func append(_ page: BotArtifactPage) {
        for item in page.items {
            let key = item.sourceKey?.nilIfEmpty ?? item.widget?.sourceKey ?? item.id
            if let index = positions[key] {
                if items[index].widget != nil && item.widget == nil {
                    items[index] = item
                }
            } else {
                positions[key] = items.count
                items.append(item)
            }
        }
        next = page.next
    }
}

nonisolated struct BotArtifact: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let updatedAt: String
    let sourceKey: String?
    let widget: ArtifactEvent?

    enum CodingKeys: String, CodingKey {
        case id, title, widget
        case updatedAt = "updated_at"
        case sourceKey = "source_key"
    }
}
