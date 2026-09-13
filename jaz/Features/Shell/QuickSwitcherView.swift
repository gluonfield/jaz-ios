import SwiftUI

private func quickSwitcherPathName(_ path: String) -> String {
    let parts = path.split { $0 == "/" || $0 == "\\" }
    return parts.last.map(String.init) ?? path
}

/// Highlights the matched query within a thread title/detail line.
private func quickSwitcherAttributedText(_ rawText: String, query: String) -> AttributedString {
    var attributed = AttributedString(rawText)
    TextFindHighlighter.apply(
        to: &attributed,
        highlight: TextFindHighlight(query: query, active: true, activeOccurrence: nil)
    )
    return attributed
}

struct QuickSwitcherView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String {
        query.trimmed
    }

    private var searchEnabled: Bool {
        trimmedQuery.count >= 2
    }

    private var localMatches: [SessionListItem] {
        guard searchEnabled else { return [] }
        let items = SessionGrouping.filterItems(
            sessionStore.sessionItems,
            projects: sessionStore.projects,
            query: trimmedQuery
        )
        return Array(items.prefix(8))
    }

    private var commands: [QuickSwitcherCommand] {
        let all = [
            QuickSwitcherCommand(
                id: "new-thread",
                title: "New Thread",
                detail: "Start a fresh session",
                systemImage: "plus.bubble"
            ) {
                navigation.showNewChat()
                dismiss()
            },
            QuickSwitcherCommand(
                id: "all-threads",
                title: "All Threads",
                detail: "Browse every visible thread",
                systemImage: "tray.full"
            ) {
                navigation.showAllThreads()
                dismiss()
            },
        ]
        guard !trimmedQuery.isEmpty else { return all }
        let needle = trimmedQuery.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return all.filter { command in
            "\(command.title) \(command.detail)"
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .contains(needle)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField

                Divider().overlay(JazTheme.border)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if !commands.isEmpty {
                            QuickSwitcherSectionTitle("Actions")
                            VStack(spacing: 5) {
                                ForEach(commands) { command in
                                    Button {
                                        command.run()
                                    } label: {
                                        QuickSwitcherCommandRow(command: command)
                                    }
                                    .buttonStyle(PressableButtonStyle())
                                }
                            }
                        }

                        if searchEnabled {
                            if !localMatches.isEmpty {
                                QuickSwitcherSectionTitle("Threads")
                                localThreadResults
                            } else if commands.isEmpty {
                                quickSwitcherEmpty(
                                    systemImage: "magnifyingglass",
                                    title: "No thread matches",
                                    detail: "Try another thread title."
                                )
                            }
                        } else if commands.isEmpty {
                            quickSwitcherEmpty(
                                systemImage: "magnifyingglass",
                                title: "Type to search",
                                detail: "Search your thread titles."
                            )
                        }
                    }
                    .padding(14)
                }
            }
            .background(JazTheme.bg)
            .navigationTitle("Quick Switcher")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .medium))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            searchFocused = true
        }
    }

    private var searchField: some View {
        HStack(spacing: 2) {
            Image(systemName: "magnifyingglass")
                .font(.jazSystem(21, weight: .regular))
                .foregroundStyle(JazTheme.ink)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)

            TextField("Search threads, actions", text: $query)
                .font(.jazSystem(18))
                .foregroundStyle(JazTheme.ink)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($searchFocused)
                .submitLabel(.go)
                .onSubmit(selectFirstResult)

            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.jazSystem(15, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .jazInputSurface()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var localThreadResults: some View {
        VStack(spacing: 5) {
            ForEach(localMatches) { item in
                Button {
                    navigation.selectSession(item.session.id)
                    dismiss()
                } label: {
                    QuickSwitcherLocalThreadRow(
                        item: item,
                        query: trimmedQuery,
                        projectName: projectName(for: item.session)
                    )
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel(item.session.displayTitle)
            }
        }
    }

    private func projectName(for session: JazSession) -> String? {
        let path = session.runtimeRef?.projectPath?.trimmed.isEmpty == false
            ? session.runtimeRef?.projectPath?.trimmed
            : session.runtimeRef?.cwd?.trimmed
        guard let path, !path.isEmpty else { return nil }
        if let project = sessionStore.projects.first(where: { $0.path == path }) {
            return project.name
        }
        return quickSwitcherPathName(path)
    }

    @ViewBuilder
    private func quickSwitcherEmpty(systemImage: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .font(.jazSystem(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 22, height: 22)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(detail)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface.opacity(0.74))
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    private func selectFirstResult() {
        if let command = commands.first {
            command.run()
            return
        }
        guard let item = localMatches.first else { return }
        navigation.selectSession(item.session.id)
        dismiss()
    }
}

private struct QuickSwitcherCommand: Identifiable {
    var id: String
    var title: String
    var detail: String
    var systemImage: String
    var run: () -> Void
}

private struct QuickSwitcherSectionTitle: View {
    var title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(JazFont.ui(11, weight: .semibold))
            .foregroundStyle(JazTheme.ink3)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct QuickSwitcherCommandRow: View {
    var command: QuickSwitcherCommand

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: command.systemImage)
                .font(.jazSystem(14, weight: .semibold))
                .foregroundStyle(JazTheme.primary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(JazTheme.primarySoft))

            VStack(alignment: .leading, spacing: 3) {
                Text(command.title)
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(command.detail)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
            }
            Spacer(minLength: 8)
            Image(systemName: "return")
                .font(.jazSystem(12, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
    }
}

private struct QuickSwitcherLocalThreadRow: View {
    var item: SessionListItem
    var query: String
    var projectName: String?

    private var session: JazSession {
        item.session
    }

    private var detailText: String {
        [
            projectName,
            session.runtimeRef?.agent?.trimmed,
            session.model?.trimmed,
        ]
            .compactMap { value -> String? in
                let trimmed = value?.trimmed ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            if item.child {
                Image(systemName: "arrow.turn.down.right")
                    .font(.jazSystem(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 12)
            }

            StatusDot(
                status: session.status,
                error: session.error,
                updatedAt: session.updatedAt,
                lastActivityAt: session.lastAttentionAt
            )

            if session.isACP {
                RuntimeBadge(session: session)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(quickSwitcherAttributedText(session.displayTitle, query: query))
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !detailText.isEmpty {
                    Text(quickSwitcherAttributedText(detailText, query: query))
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                if session.pinned == true {
                    Image(systemName: "pin.fill")
                        .font(.jazSystem(10, weight: .medium))
                        .foregroundStyle(JazTheme.primary)
                }
                Text(RelativeTime.string(from: session.lastAttentionAt))
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
    }
}
