import SwiftUI

/// Flat list of thread rows shared by the ungrouped list, search results, and
/// the All-threads view — they differ only in their outer scroll/padding/frame.
struct ThreadRowList: View {
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var items: [SessionListItem]
    var shortcuts: [String: Int] = [:]
    var showsPinIcon = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(items) { item in
                ThreadRow(
                    item: item,
                    selected: navigation.selectedSessionID == item.session.id,
                    shortcutIndex: shortcuts[item.session.id],
                    showsPinIcon: showsPinIcon
                ) {
                    navigation.selectSession(item.session.id)
                }
                .transition(.threadRowMembership)
            }
        }
        .animation(.threadListMembership(reduceMotion: reduceMotion), value: items.map(\.id))
    }
}

struct ThreadRow: View {
    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(ProjectStore.self) private var projectStore: ProjectStore?
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var item: SessionListItem
    var selected: Bool
    var shortcutIndex: Int?
    var showsPinIcon = false
    var action: () -> Void

    @State private var busy = false
    @State private var leaving = false
    @State private var actionError: String?

    var body: some View {
        Button(action: action) {
            rowContent
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .threadKeyboardShortcut(shortcutIndex)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? JazTheme.surface : Color.clear)
        )
        .opacity(leaving ? 0 : 1)
        .contextMenu {
            if connection?.canWriteWorkspace ?? true {
                Button {
                    Task { await setPinned(!(item.session.pinned == true)) }
                } label: {
                    Label(item.session.pinned == true ? "Unpin thread" : "Pin thread", systemImage: item.session.pinned == true ? "pin.slash" : "pin")
                }
                if let projectStore,
                   projectStore.supportsCanonicalProjects,
                   !item.session.isSourced {
                    let writableProjects = projectStore.projects.filter { $0.canContribute && !$0.archived }
                    let currentSpaceID = item.session.spaceID?.trimmed.nilIfEmpty
                    if !writableProjects.isEmpty || currentSpaceID != nil {
                        Menu {
                            if currentSpaceID != nil {
                                Button {
                                    Task { await move(to: nil, projectName: nil) }
                                } label: {
                                    Label("Remove from Project", systemImage: "folder.badge.minus")
                                }
                                if !writableProjects.isEmpty {
                                    Divider()
                                }
                            }
                            ForEach(writableProjects) { project in
                                Button {
                                    Task { await move(to: project.id, projectName: project.name) }
                                } label: {
                                    Label(
                                        project.name,
                                        systemImage: currentSpaceID == project.id ? "checkmark" : "folder"
                                    )
                                }
                            }
                        } label: {
                            Label("Move to Project", systemImage: "folder")
                        }
                    }
                }
                Button {
                    Task { await archive() }
                } label: {
                    Label("Archive thread", systemImage: "archivebox")
                }
            }
        }
        .accessibilityLabel(item.session.displayTitle)
        .alert("Thread action failed", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            HStack(alignment: .childThreadTitle, spacing: 8) {
                if item.child {
                    ChildThreadArrow(size: 14)
                        .foregroundStyle(JazTheme.ink3)
                }
                titleAndTime
            }

            Spacer(minLength: 8)

            if let shortcutIndex, horizontalSizeClass != .compact {
                Text("⌘\(shortcutIndex)")
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background(Capsule().fill(JazTheme.surface))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var titleAndTime: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if showStatusDot {
                    StatusDot(
                        status: item.session.status,
                        error: item.session.error,
                        updatedAt: item.session.updatedAt,
                        lastActivityAt: item.session.lastAttentionAt
                    )
                }
                if showsPinIcon, item.session.pinned == true {
                    Image(systemName: "pin.fill")
                        .font(.jazSystem(10, weight: .semibold))
                        .foregroundStyle(JazTheme.ink3)
                        .accessibilityLabel("Pinned")
                }
                if item.session.unread == true {
                    Circle()
                        .fill(JazTheme.primary)
                        .frame(width: 6, height: 6)
                        .accessibilityLabel("Unread")
                }
                Text(item.session.displayTitle)
                    .font(.jazSystem(16, weight: .regular))
                    .foregroundStyle(JazTheme.ink)
                    .liveShimmer(active: busy)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .alignmentGuide(.childThreadTitle) { $0[VerticalAlignment.center] }

            Text(RelativeTime.string(from: item.session.lastAttentionAt, suffix: true))
                .font(.jazSystem(12))
                .foregroundStyle(JazTheme.ink3)
                .monospacedDigit()
        }
    }

    private var showStatusDot: Bool {
        let status = item.session.status.trimmed.lowercased()
        if status == "error" || status == "failed" {
            return true
        }
        return item.session.isFreshlyRunning
    }

    private func setPinned(_ pinned: Bool) async {
        busy = true
        actionError = await sessionStore.setPinned(sessionID: item.session.id, pinned: pinned)
        busy = false
    }

    private func move(to spaceID: String?, projectName: String?) async {
        guard item.session.spaceID?.trimmed.nilIfEmpty != spaceID?.trimmed.nilIfEmpty else { return }
        busy = true
        let error = await sessionStore.moveSession(sessionID: item.session.id, toSpaceID: spaceID)
        busy = false
        if let error {
            actionError = error
        } else if let projectName {
            toastStore.show("Moved to \(projectName)")
        } else {
            toastStore.show("Removed from project")
        }
    }

    /// Once the context menu has closed, the row fades out in place and the
    /// rows below then close the empty gap, before the request returns. The
    /// row's removal takes this view's state with it, so a failure is
    /// reported as a toast.
    private func archive() async {
        let archivedID = item.session.id
        let wasSelected = selected
        try? await Task.sleep(for: .milliseconds(350))
        withAnimation(.easeOut(duration: 0.14)) {
            leaving = true
        }
        try? await Task.sleep(for: .milliseconds(140))
        if let error = await sessionStore.archive(sessionID: archivedID) {
            toastStore.show(error, style: .danger, context: "Archive thread")
        } else if wasSelected {
            navigation.showNewChat()
        }
    }
}

extension Animation {
    /// Rows closing a gap or opening one as threads leave and join a list.
    static func threadListMembership(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.9)
    }
}

extension AnyTransition {
    /// A thread leaving the list is gone before the rows below slide into its
    /// place, so their titles never overlap; one joining fades in once the gap
    /// has closed.
    static var threadRowMembership: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.15)),
            removal: .opacity.animation(.easeOut(duration: 0.1))
        )
    }
}

private extension View {
    @ViewBuilder
    func threadKeyboardShortcut(_ index: Int?) -> some View {
        if let keyEquivalent = KeyEquivalent.threadShortcut(index) {
            keyboardShortcut(keyEquivalent, modifiers: .command)
        } else {
            self
        }
    }
}

private extension KeyEquivalent {
    static func threadShortcut(_ index: Int?) -> KeyEquivalent? {
        guard let index,
              (1...9).contains(index),
              let character = String(index).first
        else { return nil }
        return KeyEquivalent(character)
    }
}
