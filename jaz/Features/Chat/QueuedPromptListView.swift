import SwiftUI

/// The thread's queue above the composer, each row with a ⋯ menu to send it
/// now, edit it or delete it.
struct QueuedPromptListView: View {
    var prompts: [QueuedMessage]
    var allowedActions: [String]
    var textOnlySteer: Bool
    var onSteer: (String) async -> String?
    var onDelete: (String) async -> String?
    var onEdit: (String, String) async -> String?
    var onReorder: ([String]) async -> String?

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var estimatedRowHeight = 80.0
    @State private var rows: [QueuedPromptRow]
    @State private var rowHeights: [QueuedPromptRow.ID: CGFloat] = [:]
    /// Rows that arrived since the last measurement. Their first measured
    /// height animates with their arrival; the queue's first layout does not.
    @State private var arrivingRows: Set<QueuedPromptRow.ID> = []
    @State private var authoritativePrompts: [QueuedMessage]
    @State private var collapsed = false
    /// Queued prompts whose send or delete is on its way. Each waits on its
    /// own row, so the other rows' menus stay in reach.
    @State private var pending: Set<String> = []
    @State private var reordering = false
    @State private var editing: QueuedPromptRow?

    init(
        prompts: [QueuedMessage],
        allowedActions: [String],
        textOnlySteer: Bool = false,
        onSteer: @escaping (String) async -> String?,
        onDelete: @escaping (String) async -> String?,
        onEdit: @escaping (String, String) async -> String?,
        onReorder: @escaping ([String]) async -> String?
    ) {
        self.prompts = prompts
        self.allowedActions = allowedActions
        self.textOnlySteer = textOnlySteer
        self.onSteer = onSteer
        self.onDelete = onDelete
        self.onEdit = onEdit
        self.onReorder = onReorder
        _rows = State(initialValue: QueuedPromptRow.rows(prompts))
        _authoritativePrompts = State(initialValue: prompts)
    }

    private var canReorder: Bool {
        allowedActions.contains("reorder") && !reordering && pending.isEmpty && editing == nil && hasReorderableRows
    }

    private var hasReorderableRows: Bool {
        rows.count > 1 && rows.allSatisfy { $0.prompt.id?.isEmpty == false }
    }

    /// Rows arriving, leaving and settling into their measured height.
    private var rowMotion: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)
    }

    private var listHeight: CGFloat {
        let contentHeight = rows.reduce(0) { height, row in
            height + (rowHeights[row.id] ?? estimatedRowHeight)
        }
        return min(contentHeight, verticalSizeClass == .compact ? 100 : 220)
    }

    var body: some View {
        Group {
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    header
                    if !collapsed {
                        List {
                            ForEach(rows) { row in
                                QueuedPromptRowView(
                                    prompt: row.prompt,
                                    allowedActions: allowedActions,
                                    canSteer: canSteer(row.prompt),
                                    actionable: actionable(row.prompt),
                                    onSteer: { perform(row) { await onSteer($0) } },
                                    onEdit: { editing = row },
                                    onDelete: { perform(row) { await onDelete($0) } }
                                )
                                    .equatable()
                                    .onGeometryChange(for: CGFloat.self) { geometry in
                                        ceil(geometry.size.height) + 20
                                    } action: { height in
                                        let arriving = arrivingRows.remove(row.id) != nil
                                        withAnimation(arriving ? rowMotion : nil) {
                                            rowHeights[row.id] = height
                                        }
                                    }
                                    .moveDisabled(!hasReorderableRows)
                                    .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 4))
                                    .listRowBackground(Color.clear)
                                    .listRowSeparatorTint(JazTheme.borderDim.opacity(0.65))
                            }
                            .onMove(perform: move)
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .environment(\.defaultMinListRowHeight, 60)
                        .frame(height: listHeight)
                        .accessibilityIdentifier("Queued messages")
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom)))
            }
        }
        .onChange(of: prompts) { _, next in
            authoritativePrompts = next
            let nextRows = QueuedPromptRow.rows(next, reusing: rows)
            let ids = Set(nextRows.map(\.id))
            arrivingRows = ids.subtracting(rows.map(\.id))
            withAnimation(rowMotion) {
                rows = nextRows
            }
            rowHeights = rowHeights.filter { ids.contains($0.key) }
        }
        .sheet(item: $editing) { row in
            QueuedPromptEditor(prompt: row.prompt) { text in
                guard let id = row.prompt.id,
                      authoritativePrompts.contains(where: { $0.id == id })
                else {
                    return "This message is no longer queued. You can copy your draft before closing."
                }
                return await onEdit(id, text)
            }
        }
    }

    private var header: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                collapsed.toggle()
            }
        } label: {
            HStack(spacing: 7) {
                Text("Queued")
                    .font(.subheadline.weight(.medium))
                    .liveShimmer(active: reordering || !pending.isEmpty)
                Text("\(rows.count)")
                    .font(.caption.monospacedDigit())
                    .contentTransition(.numericText())
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
            .foregroundStyle(JazTheme.ink3)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Queued messages, \(rows.count)")
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        .accessibilityHint("Double tap to \(collapsed ? "expand" : "collapse")")
    }

    private func canSteer(_ prompt: QueuedMessage) -> Bool {
        allowedActions.contains("steer") && !(textOnlySteer && prompt.attachmentIDs?.isEmpty == false)
    }

    /// A prompt the server has given an ID, with nothing on its way for it.
    private func actionable(_ prompt: QueuedMessage) -> Bool {
        guard let id = prompt.id, !id.isEmpty else { return false }
        return !pending.contains(id)
    }

    private func move(from source: IndexSet, to destination: Int) {
        guard canReorder else { return }
        var reordered = rows
        reordered.move(fromOffsets: source, toOffset: destination)
        guard reordered.map(\.id) != rows.map(\.id) else { return }
        let ids = reordered.compactMap { $0.prompt.id }
        rows = reordered
        reordering = true
        Task {
            let error = await onReorder(ids)
            if error != nil {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    rows = QueuedPromptRow.rows(authoritativePrompts)
                }
            }
            reordering = false
        }
    }

    /// Runs a row's action. The thread's queue applies its changes in the
    /// order they were asked for, so another row can be acted on meanwhile.
    private func perform(_ row: QueuedPromptRow, action: @escaping (String) async -> String?) {
        guard let id = row.prompt.id, !id.isEmpty, pending.insert(id).inserted else { return }
        Task {
            _ = await action(id)
            pending.remove(id)
        }
    }
}

/// A queued message and its ⋯ menu. Compared by what it draws: the chat
/// redraws for every streamed token, and redrawing the row rebuilds its open
/// menu under the finger, which drops the press on Send now.
private struct QueuedPromptRowView: View, Equatable {
    var prompt: QueuedMessage
    var allowedActions: [String]
    var canSteer: Bool
    var actionable: Bool
    var onSteer: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.prompt == rhs.prompt && lhs.canSteer == rhs.canSteer && lhs.actionable == rhs.actionable &&
            lhs.allowedActions == rhs.allowedActions
    }

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            QueuedPromptLabel(prompt: prompt)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                if prompt.action?.isEmpty != false {
                    Button(action: onSteer) {
                        Label("Send now", systemImage: "arrow.turn.up.right")
                    }
                    .disabled(!canSteer)
                    Button(action: onEdit) {
                        Label("Edit", systemImage: "pencil")
                    }
                    .disabled(!allowedActions.contains("edit"))
                }
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(!allowedActions.contains("delete"))
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!actionable)
            .accessibilityLabel("Actions for \(prompt.queueDisplayText)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue-row-\(prompt.id ?? "syncing")")
    }
}

struct QueuedPromptRow: Identifiable {
    enum ID: Hashable {
        case queued(String)
        case local(UUID)
    }

    var id: ID
    var prompt: QueuedMessage

    /// Rows for `prompts`, keeping each row's identity from `previous`: by
    /// backend ID, or for a prompt still syncing by its text, so the row a
    /// queued message lands in stays put when the backend assigns its ID.
    static func rows(_ prompts: [QueuedMessage], reusing previous: [Self] = []) -> [Self] {
        var unclaimed = previous
        return prompts.map { prompt in
            let match = unclaimed.firstIndex { $0.prompt.id != nil && $0.prompt.id == prompt.id }
                ?? unclaimed.firstIndex { $0.prompt.id == nil && $0.prompt.text == prompt.text && $0.prompt.action == prompt.action }
            if let match {
                return Self(id: unclaimed.remove(at: match).id, prompt: prompt)
            }
            return Self(id: prompt.id.map { .queued($0) } ?? .local(UUID()), prompt: prompt)
        }
    }
}

/// A queued message's text. It is not selectable: a long press anywhere on
/// the row picks the row up to reorder it.
private struct QueuedPromptLabel: View {
    var prompt: QueuedMessage
    @ScaledMetric(relativeTo: .body) private var fontSize = 16.0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(MentionText.attributed(prompt.queueDisplayText, fontSize: fontSize))
                .lineSpacing(4)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !prompt.queueMetadata.isEmpty && !prompt.text.trimmed.isEmpty {
                Text(prompt.queueMetadata.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private extension QueuedMessage {
    var queueDisplayText: String {
        if !text.trimmed.isEmpty {
            return text
        }
        if let action, !action.isEmpty {
            switch action {
            case "archive": return "Archive thread"
            case "unarchive": return "Unarchive thread"
            case "compact": return "Compact"
            case "repo/commit": return "Commit changes"
            case "repo/push": return "Push branch"
            case "repo/merge": return "Hand off to main"
            case "repo/merge-from-main": return "Update from main"
            case "repo/restore-worktree": return "Restore worktree"
            default: return action
            }
        }
        return queueMetadata.joined(separator: " · ").isEmpty ? "Queued message" : queueMetadata.joined(separator: " · ")
    }

    var queueMetadata: [String] {
        var labels: [String] = []
        if planRequested == true {
            labels.append("Plan")
        }
        if goalRequested == true {
            labels.append("Goal")
        }
        if let count = attachmentIDs?.count, count > 0 {
            labels.append("\(count) \(count == 1 ? "attachment" : "attachments")")
        }
        if let count = contexts?.count, count > 0 {
            labels.append("\(count) \(count == 1 ? "reference" : "references")")
        }
        if let count = quotes?.count, count > 0 {
            labels.append("\(count) \(count == 1 ? "quote" : "quotes")")
        }
        return labels
    }
}
