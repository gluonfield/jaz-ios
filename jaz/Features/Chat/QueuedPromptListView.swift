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
    @State private var rows: [QueuedMessage]
    @State private var rowHeights: [QueuedMessage.ID: CGFloat] = [:]
    /// Rows that arrived since the last measurement. Their first measured
    /// height animates with their arrival; the queue's first layout does not.
    @State private var arrivingRows: Set<QueuedMessage.ID> = []
    @State private var authoritativePrompts: [QueuedMessage]
    @State private var collapsed = false
    /// Queued prompts whose send or delete is on its way. Each waits on its
    /// own row, so the other rows' menus stay in reach.
    @State private var pending: Set<String> = []
    @State private var reordering = false
    @State private var editing: QueuedMessage?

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
        _rows = State(initialValue: prompts)
        _authoritativePrompts = State(initialValue: prompts)
    }

    private var canReorder: Bool {
        allowedActions.contains("reorder") && !reordering && pending.isEmpty && editing == nil && rows.count > 1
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
                                    prompt: row,
                                    allowedActions: allowedActions,
                                    canSteer: canSteer(row),
                                    actionable: !pending.contains(row.id),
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
                                    .moveDisabled(!canReorder)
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
            let ids = Set(next.map(\.id))
            arrivingRows = ids.subtracting(rows.map(\.id))
            withAnimation(rowMotion) {
                rows = next
            }
            rowHeights = rowHeights.filter { ids.contains($0.key) }
        }
        .sheet(item: $editing) { row in
            QueuedPromptEditor(prompt: row) { text in
                guard authoritativePrompts.contains(where: { $0.id == row.id }) else {
                    return "This message is no longer queued. You can copy your draft before closing."
                }
                return await onEdit(row.id, text)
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
        allowedActions.contains("steer") && prompt.action == nil && prompt.goalRequested != true &&
            prompt.planRequested != true && (prompt.imageCount ?? 0) == 0 && !(textOnlySteer && prompt.attachmentIDs?.isEmpty == false)
    }

    private func move(from source: IndexSet, to destination: Int) {
        guard canReorder else { return }
        var reordered = rows
        reordered.move(fromOffsets: source, toOffset: destination)
        guard reordered.map(\.id) != rows.map(\.id) else { return }
        let ids = reordered.map(\.id)
        rows = reordered
        reordering = true
        Task {
            let error = await onReorder(ids)
            if error != nil {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    rows = authoritativePrompts
                }
            }
            reordering = false
        }
    }

    /// Runs a row's action. The thread's queue applies its changes in the
    /// order they were asked for, so another row can be acted on meanwhile.
    private func perform(_ row: QueuedMessage, action: @escaping (String) async -> String?) {
        guard pending.insert(row.id).inserted else { return }
        Task {
            _ = await action(row.id)
            pending.remove(row.id)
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
        .accessibilityIdentifier("queue-row-\(prompt.id)")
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
        let count = (attachmentIDs?.count ?? 0) + (imageCount ?? 0)
        if count > 0 {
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
