import SwiftUI

struct ComposerMentionPanel: View {
    @Environment(PluginStore.self) private var plugins: PluginStore?
    @Environment(SkillCatalogStore.self) private var skills
    @Environment(WorkspaceFileStore.self) private var files

    var trigger: ActiveMentionTrigger
    var fileSource: WorkspaceFileSource?
    var bots: [Bot]
    var onSelect: (ComposerMentionSuggestion) -> Void

    private var searchesResources: Bool { trigger.sigil == "@" }

    private var searchedFiles: WorkspaceFileSource? { searchesResources ? fileSource : nil }

    var body: some View {
        let index = searchedFiles.flatMap { files.indexes[$0] }
        let suggestions = matches(index: index)
        let loading = skills.isLoading || (searchesResources && plugins?.loading == true)
            || searchedFiles.map(files.isLoading) == true
        let error = skills.error ?? (searchesResources ? plugins?.loadError : nil)
            ?? searchedFiles.flatMap { files.errors[$0] }

        VStack(alignment: .leading, spacing: 0) {
            Text(searchesResources ? "Type to search plugins and files" : "Type to search skills")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(searchesResources ? "Plugins & Files. Type to search." : "Search skills")
            if suggestions.isEmpty {
                if loading {
                    ProgressView()
                        .padding(.horizontal, 20)
                        .padding(.bottom, 14)
                        .accessibilityLabel("Loading suggestions")
                } else {
                    Text(error ?? "No matches")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 14)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(suggestions) { suggestion in
                            Button {
                                onSelect(suggestion)
                            } label: {
                                row(suggestion)
                                    .background(
                                        .primary.opacity(suggestion.id == suggestions.first?.id ? 0.085 : 0),
                                        in: .rect(cornerRadius: 16)
                                    )
                            }
                            .buttonStyle(PressableButtonStyle())
                            .accessibilityLabel("\(suggestion.label), \(suggestion.kind.title)")
                        }
                        if index?.truncated == true {
                            Text("File index is limited")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(8)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .defaultScrollAnchor(.top)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.never)
            }
        }
        .foregroundStyle(JazTheme.ink)
        .accessibilityElement(children: .contain)
        .task(id: trigger.sigil) {
            async let catalog: Void = skills.load(force: true)
            if searchesResources { await plugins?.refresh() }
            await catalog
        }
        .task(id: searchedFiles) {
            guard let searchedFiles, case .project = searchedFiles else { return }
            await files.load(searchedFiles, force: true)
        }
    }

    private func matches(index: WorkspaceFileIndex?) -> [ComposerMentionSuggestion] {
        let skillMatches = ComposerMentionSuggester.skillSuggestions(skills: skills.skills, trigger: trigger)
        guard searchesResources else { return skillMatches }
        let suggestions = ComposerMentionSuggester.botSuggestions(bots: bots, trigger: trigger)
            + ComposerMentionSuggester.pluginSuggestions(plugins: plugins?.catalog ?? [], trigger: trigger)
            + skillMatches
            + ComposerMentionSuggester.fileSuggestions(index: index, trigger: trigger)
        return trigger.query.isEmpty ? suggestions : suggestions.sorted(by: ComposerMentionSuggester.orderedBefore)
    }

    private func row(_ suggestion: ComposerMentionSuggestion) -> some View {
        HStack(spacing: 12) {
            icon(suggestion.kind)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(suggestion.label)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(suggestion.kind.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func icon(_ kind: ComposerMentionKind) -> some View {
        switch kind {
        case .plugin(let plugin): PluginIcon(plugin: plugin, side: 23)
        case .bot(let avatar): BotFace(avatar: avatar, size: 23)
        case .skill: Image(systemName: "sparkles").foregroundStyle(JazTheme.primary)
        case .directory: Image(systemName: "folder").foregroundStyle(JazTheme.accent)
        case .file: Image(systemName: "doc.text").foregroundStyle(JazTheme.primary)
        }
    }
}
