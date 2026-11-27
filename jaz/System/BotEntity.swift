import AppIntents
import Foundation

nonisolated struct BotEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Bot"
    static let defaultQuery = BotEntityQuery()
    static let askEachTime = BotEntity(id: "ask-each-time", name: "Ask Each Time")

    let id: String
    let name: String
    var workspace: String?
    var image: Data?

    var displayRepresentation: DisplayRepresentation {
        if id == Self.askEachTime.id {
            return DisplayRepresentation(title: "Ask Each Time", image: .init(systemName: "questionmark.circle"))
        }
        let icon = image.map { DisplayRepresentation.Image(data: $0, isTemplate: false) }
        return DisplayRepresentation(
            title: "\(name)",
            subtitle: workspace.map { "\($0)" },
            image: icon ?? .init(systemName: "person.crop.circle")
        )
    }
}

struct BotEntityQuery: EntityStringQuery {
    @Dependency private var connection: ConnectionStore

    init() {}

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [BotEntity] {
        let entities = [BotEntity.askEachTime] + connection.cachedShortcutBots()
        let byID = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        return identifiers.compactMap { id in
            if let entity = byID[id] { return entity }
            // Keep a saved selection explicit if the bot or its account was removed.
            guard ShortcutBotID(id) != nil else { return nil }
            return BotEntity(id: id, name: String(localized: "Unavailable Bot"))
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [BotEntity] {
        [BotEntity.askEachTime] + (await connection.suggestedShortcutBots())
    }

    @MainActor
    func entities(matching string: String) async throws -> [BotEntity] {
        let entities = try await suggestedEntities()
        let term = string.trimmed
        guard !term.isEmpty else { return entities }
        return entities.filter {
            $0.name.localizedStandardContains(term) || $0.workspace?.localizedStandardContains(term) == true
        }
    }
}

extension IntentParameter<BotEntity?> {
    @MainActor
    func shortcutBot(in connection: ConnectionStore) async throws -> BotEntity? {
        guard wrappedValue?.id == BotEntity.askEachTime.id else { return wrappedValue }
        let choices = await connection.suggestedShortcutBots()
        try Task.checkCancellation()
        guard !choices.isEmpty else { throw ShortcutBotError.noBots }
        return try await requestDisambiguation(among: choices, dialog: "Which Jaz bot?")
    }
}
