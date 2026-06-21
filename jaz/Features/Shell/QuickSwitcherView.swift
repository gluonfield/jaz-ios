import SwiftUI

private let quickSwitcherSearchStartMarker: Character = "\u{1F}"
private let quickSwitcherSearchEndMarker: Character = "\u{1E}"

struct QuickSwitcherView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [ThreadSearchResult] = []
    @State private var searching = false
    @State private var unavailable = false
    @State private var error: String?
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

    private var transcriptResults: [ThreadSearchResult] {
        let localIDs = Set(localMatches.map(\.session.id))
        return results.filter { result in
            result.messageSeq != nil || !localIDs.contains(result.threadID)
        }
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
                            }

                            if shouldShowTranscriptSection {
                                QuickSwitcherSectionTitle("Transcript Matches")
                                transcriptThreadResults
                            }
                        } else if commands.isEmpty {
                            quickSwitcherEmpty(
                                systemImage: "magnifyingglass",
                                title: "Type to search",
                                detail: "Search thread titles and transcript messages."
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
        .task(id: trimmedQuery) {
            await searchThreads()
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(searchFocused ? JazTheme.primary : JazTheme.ink3)
                .frame(width: 18, height: 18)

            TextField("Search threads, actions", text: $query)
                .font(JazFont.ui(15))
                .foregroundStyle(JazTheme.ink)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($searchFocused)
                .submitLabel(.go)
                .onSubmit(selectFirstResult)

            if searching {
                ProgressView()
                    .controlSize(.small)
                    .tint(JazTheme.primary)
            } else if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty && !searching ? 14 : 4)
        .padding(.vertical, 10)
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

    private var shouldShowTranscriptSection: Bool {
        searching || unavailable || error != nil || !transcriptResults.isEmpty || localMatches.isEmpty
    }

    @ViewBuilder
    private var transcriptThreadResults: some View {
        if searching && results.isEmpty {
            QuickSwitcherSkeletonRows()
        } else if unavailable {
            quickSwitcherEmpty(
                systemImage: "text.magnifyingglass",
                title: "Transcript search unavailable",
                detail: localMatches.isEmpty
                    ? "Showing local thread filtering only."
                    : "Local thread matches are still available above."
            )
        } else if let error, !error.isEmpty {
            quickSwitcherEmpty(
                systemImage: "wifi.exclamationmark",
                title: "Search failed",
                detail: error
            )
        } else if results.isEmpty {
            quickSwitcherEmpty(
                systemImage: "magnifyingglass",
                title: "No thread matches",
                detail: "Try another title, message, model, or agent."
            )
        } else {
            VStack(spacing: 5) {
                ForEach(transcriptResults) { result in
                    Button {
                        navigation.selectSession(result.threadID, messageSeq: result.messageSeq)
                        dismiss()
                    } label: {
                        QuickSwitcherThreadRow(result: result, query: trimmedQuery)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(result.quickSwitcherAccessibilityLabel)
                }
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
                .font(.system(size: 14, weight: .semibold))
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
        if let item = localMatches.first {
            navigation.selectSession(item.session.id)
            dismiss()
            return
        }
        guard let result = transcriptResults.first else { return }
        navigation.selectSession(result.threadID, messageSeq: result.messageSeq)
        dismiss()
    }

    private func searchThreads() async {
        let query = trimmedQuery
        guard query.count >= 2 else {
            results = []
            searching = false
            unavailable = false
            error = nil
            return
        }

        searching = true
        unavailable = false
        error = nil

        do {
            try await Task.sleep(for: .milliseconds(140))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }

        guard let repository = connection.repository else {
            results = []
            searching = false
            error = APIError.missingRepository.localizedDescription
            return
        }

        do {
            let loaded = try await repository.searchThreads(
                query: query,
                roles: [],
                includeArchived: false,
                limit: 16
            )
            guard !Task.isCancelled, trimmedQuery == query else { return }
            results = loaded
            searching = false
        } catch let apiError as APIError {
            guard !Task.isCancelled, trimmedQuery == query else { return }
            results = []
            searching = false
            if case let .http(status, _) = apiError, status == 404 {
                unavailable = true
                error = nil
            } else {
                error = apiError.localizedDescription
            }
        } catch {
            guard !Task.isCancelled, trimmedQuery == query else { return }
            results = []
            searching = false
            self.error = error.localizedDescription
        }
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
                .font(.system(size: 14, weight: .semibold))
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
                .font(.system(size: 12, weight: .semibold))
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
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 12)
            }

            StatusDot(status: session.status, error: session.error)

            if session.runtime == "acp" {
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
                        .font(.system(size: 10, weight: .medium))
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

private struct QuickSwitcherThreadRow: View {
    var result: ThreadSearchResult
    var query: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            statusMarker

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Text(quickSwitcherAttributedText(result.displayTitle, query: query))
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if result.archived == true {
                        QuickSwitcherChip(label: "archived", systemImage: "archivebox")
                    }
                }

                if let snippet = result.quickSwitcherSnippet {
                    Text(quickSwitcherAttributedText(snippet, query: query, useMarkers: true))
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    if let roleLabel = result.quickSwitcherRoleLabel {
                        QuickSwitcherChip(label: roleLabel, systemImage: result.quickSwitcherRoleIcon)
                    }
                    if let runtimeLabel = result.threadRuntime?.trimmed, !runtimeLabel.isEmpty {
                        QuickSwitcherChip(label: runtimeLabel, systemImage: "cpu")
                    }
                    if let messageSeq = result.messageSeq {
                        Text("#\(messageSeq)")
                            .font(JazFont.mono(10, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                Text(RelativeTime.string(from: result.lastAttentionAt))
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
                if let hitCount = result.hitCount, hitCount > 1 {
                    Text("\(hitCount) hits")
                        .font(JazFont.mono(10, weight: .medium))
                        .foregroundStyle(JazTheme.primaryStrong)
                        .monospacedDigit()
                }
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

    @ViewBuilder
    private var statusMarker: some View {
        switch result.threadStatus?.trimmed.lowercased() {
        case "running":
            Circle()
                .fill(JazTheme.running)
                .frame(width: 7, height: 7)
                .symbolEffect(.pulse)
                .padding(.top, 7)
        case "error", "failed":
            Circle()
                .fill(JazTheme.danger)
                .frame(width: 7, height: 7)
                .padding(.top, 7)
        default:
            Circle()
                .fill(JazTheme.border)
                .frame(width: 7, height: 7)
                .padding(.top, 7)
                .opacity(0.7)
        }
    }
}

private struct QuickSwitcherChip: View {
    var label: String
    var systemImage: String

    var body: some View {
        Label {
            Text(label)
                .lineLimit(1)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .semibold))
        }
        .font(JazFont.mono(10, weight: .medium))
        .foregroundStyle(JazTheme.ink2)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(Capsule().fill(JazTheme.surface2))
    }
}

private struct QuickSwitcherSkeletonRows: View {
    var body: some View {
        VStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(JazTheme.surface2.opacity(0.78))
                        .frame(width: CGFloat([170, 220, 150][index]), height: 12)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(JazTheme.surface2.opacity(0.52))
                        .frame(width: CGFloat([230, 185, 250][index]), height: 10)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                        .fill(JazTheme.surface.opacity(0.68))
                )
                .redacted(reason: .placeholder)
            }
        }
        .accessibilityLabel("Searching threads")
    }
}

private func quickSwitcherAttributedText(
    _ rawText: String,
    query: String,
    useMarkers: Bool = false
) -> AttributedString {
    var attributed = AttributedString()
    var buffer = ""
    var highlighted = false
    var foundMarker = false

    func appendBuffer() {
        guard !buffer.isEmpty else { return }
        var segment = AttributedString(buffer)
        if highlighted {
            segment.backgroundColor = JazTheme.accentSoft.opacity(0.9)
            segment.foregroundColor = JazTheme.ink
        }
        attributed += segment
        buffer = ""
    }

    if useMarkers {
        for character in rawText {
            if character == quickSwitcherSearchStartMarker {
                appendBuffer()
                highlighted = true
                foundMarker = true
            } else if character == quickSwitcherSearchEndMarker {
                appendBuffer()
                highlighted = false
                foundMarker = true
            } else {
                buffer.append(character)
            }
        }
        appendBuffer()
    } else {
        attributed = AttributedString(rawText)
    }

    if useMarkers && foundMarker {
        return attributed
    }

    if attributed.characters.isEmpty {
        attributed = AttributedString(rawText)
    }
    TextFindHighlighter.apply(
        to: &attributed,
        highlight: TextFindHighlight(query: query, active: true, activeOccurrence: nil)
    )
    return attributed
}

private func quickSwitcherPathName(_ path: String) -> String {
    let parts = path.split { $0 == "/" || $0 == "\\" }
    return parts.last.map(String.init) ?? path
}

private extension ThreadSearchResult {
    var quickSwitcherSnippet: String? {
        guard let snippet = snippet?.trimmed, !snippet.isEmpty else { return nil }
        return snippet
    }

    var quickSwitcherRoleLabel: String? {
        switch role?.trimmed.lowercased() {
        case "user":
            return "user"
        case "assistant":
            return "assistant"
        case let value? where !value.isEmpty:
            return value
        default:
            return nil
        }
    }

    var quickSwitcherRoleIcon: String {
        switch role?.trimmed.lowercased() {
        case "user":
            return "person"
        case "assistant":
            return "sparkles"
        default:
            return "bubble.left"
        }
    }

    var quickSwitcherAccessibilityLabel: String {
        let parts = [
            displayTitle,
            quickSwitcherRoleLabel,
            quickSwitcherSnippet.map { value in
                value
                    .replacingOccurrences(of: String(quickSwitcherSearchStartMarker), with: "")
                    .replacingOccurrences(of: String(quickSwitcherSearchEndMarker), with: "")
            },
        ].compactMap { value -> String? in
            let trimmed = value?.trimmed ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return parts.joined(separator: ", ")
    }
}
