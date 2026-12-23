import Foundation

enum ComposerMentionKind: Hashable {
    case skill
    case file
    case directory
    case bot(BotAvatar)
    case plugin(Plugin)

    var title: String {
        switch self {
        case .skill: "Skill"
        case .file: "File"
        case .directory: "Folder"
        case .bot: "Bot"
        case .plugin: "Plugin"
        }
    }
}

struct ComposerMentionSuggestion: Identifiable {
    let kind: ComposerMentionKind
    let label: String
    let match: FuzzyMatch
    let token: InlineMentionToken

    var id: String { token.expansion }

    init?(kind: ComposerMentionKind, label: String, sigil: Character, name: String, target: String, query: String) {
        guard !name.isEmpty, !target.isEmpty, let match = FuzzyMatcher.match(query: query, candidate: label) else {
            return nil
        }
        self.kind = kind
        self.label = label
        self.match = match
        token = InlineMentionToken(
            display: "\(sigil)\(name)",
            expansion: MentionCodec.encode(sigil: sigil, name: name, target: target)
        )
    }
}

enum ComposerMentionSuggester {
    static func botSuggestions(bots: [Bot], trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        let matches = bots.compactMap { bot in
            let label = BotDirectory.mentionLabel(bot.name)
            return ComposerMentionSuggestion(
                kind: .bot(bot.avatar), label: label, sigil: "@", name: label,
                target: BotDirectory.target(for: bot.id), query: trigger.query
            )
        }
        return Array(matches.sorted(by: orderedBefore).prefix(6))
    }

    static func pluginSuggestions(plugins: [Plugin], trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        let matches = plugins.compactMap { plugin -> ComposerMentionSuggestion? in
            guard plugin.installed == true, plugin.enabled == true, plugin.auth?.connected != false, !plugin.needsConfig else {
                return nil
            }
            return ComposerMentionSuggestion(
                kind: .plugin(plugin), label: plugin.displayName, sigil: "@", name: BotDirectory.mentionLabel(plugin.displayName),
                target: "plugin:\(plugin.id)", query: trigger.query
            )
        }
        return matches.sorted(by: orderedBefore)
    }

    static func skillSuggestions(skills: [SkillInfo], trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        let matches = skills.compactMap { skill in
            ComposerMentionSuggestion(
                kind: .skill, label: skill.name, sigil: "$", name: skill.name,
                target: skill.path, query: trigger.query
            )
        }
        return Array(matches.sorted(by: orderedBefore).prefix(20))
    }

    static func fileSuggestions(index: WorkspaceFileIndex?, trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        guard let index, !index.root.isEmpty else { return [] }
        let limit = 20
        let root = index.root.hasSuffix("/") ? index.root : index.root + "/"
        var top: [ComposerMentionSuggestion] = []
        for entry in index.entries {
            guard let suggestion = ComposerMentionSuggestion(
                kind: entry.dir ? .directory : .file, label: entry.path, sigil: "@", name: entry.path,
                target: root + entry.path, query: trigger.query
            ) else { continue }
            let rank = top.firstIndex { fileOrderedBefore(suggestion, $0) } ?? top.endIndex
            guard rank < limit else { continue }
            top.insert(suggestion, at: rank)
            if top.count > limit { top.removeLast() }
        }
        return top
    }

    nonisolated static func orderedBefore(_ lhs: ComposerMentionSuggestion, _ rhs: ComposerMentionSuggestion) -> Bool {
        if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
        return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
    }

    private static func fileOrderedBefore(_ lhs: ComposerMentionSuggestion, _ rhs: ComposerMentionSuggestion) -> Bool {
        if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
        if lhs.kind != rhs.kind { return lhs.kind == .directory }
        let lhsDepth = lhs.label.filter { $0 == "/" }.count
        let rhsDepth = rhs.label.filter { $0 == "/" }.count
        if lhsDepth != rhsDepth { return lhsDepth < rhsDepth }
        if lhs.label.count != rhs.label.count { return lhs.label.count < rhs.label.count }
        return orderedBefore(lhs, rhs)
    }
}
