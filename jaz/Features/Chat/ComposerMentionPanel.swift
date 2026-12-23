import SwiftUI

struct ComposerMentionPanel: View {
    var sigil: Character
    var loading: Bool
    var error: String?
    var truncated: Bool
    var suggestions: [ComposerMentionSuggestion]
    var onSelect: (ComposerMentionSuggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(sigil == "$" ? "Type to search skills" : "Type to search plugins and files")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(sigil == "$" ? "Search skills" : "Plugins & Files. Type to search.")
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
                        if truncated {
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
