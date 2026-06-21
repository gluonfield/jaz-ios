import SwiftUI
import UniformTypeIdentifiers

struct QueuedPromptListView: View {
    var prompts: [QueuedMessage]
    var steerDisabled: Bool
    var onSteer: (Int) -> Void
    var onDelete: (Int) -> Void
    var onEdit: (Int, String) -> Void
    var onMove: (Int, Int) -> Void

    @State private var items: [KeyedQueuedPrompt]
    @State private var nextID: Int
    @State private var syncedSignature: String
    @State private var editingID: Int?
    @State private var draft = ""
    @State private var draggingID: Int?
    @State private var dropTargetID: Int?

    init(
        prompts: [QueuedMessage],
        steerDisabled: Bool,
        onSteer: @escaping (Int) -> Void,
        onDelete: @escaping (Int) -> Void,
        onEdit: @escaping (Int, String) -> Void,
        onMove: @escaping (Int, Int) -> Void
    ) {
        self.prompts = prompts
        self.steerDisabled = steerDisabled
        self.onSteer = onSteer
        self.onDelete = onDelete
        self.onEdit = onEdit
        self.onMove = onMove
        let initialItems = Self.keyedItems(from: prompts, startingAt: 0)
        _items = State(initialValue: initialItems.items)
        _nextID = State(initialValue: initialItems.nextID)
        _syncedSignature = State(initialValue: Self.queueSignature(prompts))
    }

    var body: some View {
        Group {
            if !items.isEmpty {
                let dragDisabled = editingID != nil

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                        Text("Queued")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Text("\(items.count)")
                            .font(JazFont.mono(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                            .padding(.horizontal, 6)
                            .frame(height: 20)
                            .background(Capsule().fill(JazTheme.bg))
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 9)

                    VStack(spacing: 1) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            row(for: item, at: index, dragDisabled: dragDisabled)
                        }
                    }
                    .padding(.bottom, 7)
                }
                .jazPanelBackground(cornerRadius: JazTheme.radiusCard)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .onChange(of: prompts) { _, prompts in
            reconcile(with: prompts)
        }
    }

    private func row(for item: KeyedQueuedPrompt, at index: Int, dragDisabled: Bool) -> some View {
        QueuedPromptRow(
            prompt: item.prompt,
            index: index,
            count: items.count,
            editing: editingID == item.id,
            draft: draft,
            dragging: draggingID == item.id,
            dropTarget: dropTargetID == item.id && draggingID != item.id,
            dragDisabled: dragDisabled,
            steerDisabled: steerDisabled,
            onStartEdit: { startEdit(item) },
            onDraftChange: { draft = $0 },
            onSubmitEdit: { submitEdit(id: item.id) },
            onCancelEdit: cancelEdit,
            onSteer: { perform(onSteer, for: item.id) },
            onDelete: { perform(onDelete, for: item.id) },
            onMoveUp: { move(id: item.id, offset: -1) },
            onMoveDown: { move(id: item.id, offset: 1) },
            onDragStarted: { startDrag(id: item.id) },
            onDropTargetChanged: { updateDropTarget(id: item.id, targeted: $0) },
            onDrop: { performDrop(on: item.id) }
        )
    }

    private func index(for id: KeyedQueuedPrompt.ID) -> Int? {
        items.firstIndex { $0.id == id }
    }

    private func startEdit(_ item: KeyedQueuedPrompt) {
        editingID = item.id
        draft = item.prompt.text
    }

    private func submitEdit(id: KeyedQueuedPrompt.ID) {
        let trimmed = draft.trimmed
        if !trimmed.isEmpty, let currentIndex = index(for: id) {
            onEdit(currentIndex, trimmed)
        }
        cancelEdit()
    }

    private func cancelEdit() {
        editingID = nil
        draft = ""
    }

    private func perform(_ action: (Int) -> Void, for id: KeyedQueuedPrompt.ID) {
        guard let currentIndex = index(for: id) else { return }
        action(currentIndex)
    }

    private func move(id: KeyedQueuedPrompt.ID, offset: Int) {
        guard let currentIndex = index(for: id) else { return }
        onMove(currentIndex, currentIndex + offset)
    }

    private func startDrag(id: KeyedQueuedPrompt.ID) -> NSItemProvider {
        draggingID = id
        dropTargetID = nil
        return NSItemProvider(object: "\(id)" as NSString)
    }

    private func updateDropTarget(id: KeyedQueuedPrompt.ID, targeted: Bool) {
        guard draggingID != nil, draggingID != id else {
            if dropTargetID == id {
                dropTargetID = nil
            }
            return
        }
        dropTargetID = targeted ? id : (dropTargetID == id ? nil : dropTargetID)
    }

    private func performDrop(on id: KeyedQueuedPrompt.ID) -> Bool {
        defer {
            draggingID = nil
            dropTargetID = nil
        }
        guard let draggingID,
              let from = index(for: draggingID),
              let to = index(for: id),
              from != to,
              items.indices.contains(from),
              items.indices.contains(to)
        else { return false }
        onMove(from, to)
        return true
    }

    private func reconcile(with prompts: [QueuedMessage]) {
        let signature = Self.queueSignature(prompts)
        guard signature != syncedSignature else { return }
        syncedSignature = signature

        var pooled: [String: [KeyedQueuedPrompt]] = [:]
        for item in items {
            pooled[Self.queuePromptSignature(item.prompt), default: []].append(item)
        }

        var nextItems: [KeyedQueuedPrompt] = []
        var nextAvailableID = self.nextID
        for prompt in prompts {
            let promptSignature = Self.queuePromptSignature(prompt)
            if var candidates = pooled[promptSignature], !candidates.isEmpty {
                var item = candidates.removeFirst()
                item.prompt = prompt
                pooled[promptSignature] = candidates
                nextItems.append(item)
            } else {
                nextItems.append(KeyedQueuedPrompt(id: nextAvailableID, prompt: prompt))
                nextAvailableID += 1
            }
        }

        items = nextItems
        self.nextID = nextAvailableID
        if let editingID, !items.contains(where: { $0.id == editingID }) {
            self.editingID = nil
            draft = ""
        }
        draggingID = nil
        dropTargetID = nil
    }

    nonisolated private static func keyedItems(
        from prompts: [QueuedMessage],
        startingAt startID: Int
    ) -> (items: [KeyedQueuedPrompt], nextID: Int) {
        var id = startID
        let items = prompts.map { prompt in
            defer { id += 1 }
            return KeyedQueuedPrompt(id: id, prompt: prompt)
        }
        return (items, id)
    }

    nonisolated private static func queueSignature(_ prompts: [QueuedMessage]) -> String {
        prompts.map(queuePromptSignature).joined(separator: "\u{1D}")
    }

    nonisolated private static func queuePromptSignature(_ prompt: QueuedMessage) -> String {
        [
            prompt.text,
            (prompt.attachmentIDs ?? []).joined(separator: "\u{1F}"),
            prompt.planRequested == true ? "plan" : ""
        ].joined(separator: "\u{1E}")
    }
}

private struct KeyedQueuedPrompt: Identifiable, Hashable {
    var id: Int
    var prompt: QueuedMessage
}

private struct QueuedPromptRow: View {
    var prompt: QueuedMessage
    var index: Int
    var count: Int
    var editing: Bool
    var draft: String
    var dragging: Bool
    var dropTarget: Bool
    var dragDisabled: Bool
    var steerDisabled: Bool
    var onStartEdit: () -> Void
    var onDraftChange: (String) -> Void
    var onSubmitEdit: () -> Void
    var onCancelEdit: () -> Void
    var onSteer: () -> Void
    var onDelete: () -> Void
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onDragStarted: () -> NSItemProvider
    var onDropTargetChanged: (Bool) -> Void
    var onDrop: () -> Bool

    @FocusState private var editFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            reorderHandle
                .padding(.top, editing ? 0 : 1)

            if editing {
                TextField("Queued prompt", text: Binding(get: { draft }, set: onDraftChange))
                    .font(JazFont.ui(13))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 40)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                            .fill(JazTheme.bg)
                    )
                    .focused($editFocused)
                    .submitLabel(.done)
                    .onSubmit(onSubmitEdit)
                    .onAppear {
                        focusEditorIfNeeded()
                    }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    MentionText(text: prompt.text, fontSize: 13)
                        .lineLimit(2)
                    if prompt.attachmentIDs?.isEmpty == false || prompt.planRequested == true {
                        HStack(spacing: 6) {
                            if let count = prompt.attachmentIDs?.count, count > 0 {
                                QueuePill(systemImage: "paperclip", title: "\(count)")
                            }
                            if prompt.planRequested == true {
                                QueuePill(systemImage: "list.bullet.clipboard", title: "Plan")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 4) {
                if editing {
                    IconButton(systemImage: "checkmark", tint: JazTheme.primary, action: onSubmitEdit)
                        .disabled(draft.trimmed.isEmpty)
                    IconButton(systemImage: "xmark", action: onCancelEdit)
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button(action: onSteer) {
                        Label("Steer", systemImage: "arrow.turn.down.right")
                            .font(JazFont.ui(11, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 40)
                            .background(Capsule().fill(JazTheme.primarySoft))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(steerDisabled)
                    .opacity(steerDisabled ? 0.45 : 1)

                    Menu {
                        Button {
                            onMoveUp()
                        } label: {
                            Label("Move up", systemImage: "chevron.up")
                        }
                        .disabled(index == 0)

                        Button {
                            onMoveDown()
                        } label: {
                            Label("Move down", systemImage: "chevron.down")
                        }
                        .disabled(index >= count - 1)

                        Divider()

                        Button {
                            onStartEdit()
                        } label: {
                            Label("Edit queued prompt", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label("Delete queued prompt", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(JazTheme.ink3)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(JazTheme.surface2))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel("Queued prompt actions")
                }
            }
            .padding(.top, editing ? 0 : 1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 58)
        .background(rowBackground)
        .overlay(alignment: .top) {
            if dropTarget {
                Capsule()
                    .fill(JazTheme.primary)
                    .frame(height: 2)
                    .padding(.horizontal, 10)
            }
        }
        .opacity(dragging ? 0.62 : 1)
        .onDrop(
            of: [UTType.text],
            isTargeted: Binding(
                get: { dropTarget },
                set: onDropTargetChanged
            ),
            perform: { _ in onDrop() }
        )
        .animation(.easeOut(duration: 0.14), value: dragging)
        .animation(.easeOut(duration: 0.14), value: dropTarget)
        .onChange(of: editing) { _, editing in
            if editing {
                focusEditorIfNeeded()
            } else {
                editFocused = false
            }
        }
    }

    private var rowBackground: Color {
        if editing { return JazTheme.surface2.opacity(0.75) }
        if dropTarget { return JazTheme.primarySoft.opacity(0.62) }
        if dragging { return JazTheme.primarySoft.opacity(0.35) }
        return .clear
    }

    @ViewBuilder
    private var reorderHandle: some View {
        let handle = Image(systemName: "line.3.horizontal")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(dragDisabled ? JazTheme.ink3.opacity(0.45) : JazTheme.ink3)
            .frame(width: 40, height: 40)
            .background(Circle().fill(dragging ? JazTheme.primarySoft : JazTheme.bg.opacity(0.001)))
            .contentShape(Circle())
            .accessibilityLabel("Drag queued prompt to reorder")

        if dragDisabled {
            handle
        } else {
            handle.onDrag(onDragStarted)
        }
    }

    private func focusEditorIfNeeded() {
        guard editing else { return }
        DispatchQueue.main.async {
            editFocused = true
        }
    }
}

private struct QueuePill: View {
    var systemImage: String
    var title: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(JazFont.ui(10, weight: .medium))
            .foregroundStyle(JazTheme.ink3)
            .padding(.horizontal, 6)
            .frame(height: 19)
            .background(Capsule().fill(JazTheme.bg))
    }
}

private struct IconButton: View {
    var systemImage: String
    var tint: Color = JazTheme.ink3
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(Circle().fill(JazTheme.bg))
        }
        .buttonStyle(PressableButtonStyle())
    }
}
