import SwiftUI

struct BoardsView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(NavigationStore.self) private var navigation

    @State private var showCreateSheet = false

    private var personalBoards: [CloudBoard] {
        cloudWorkspace.boards.filter(\.isPersonal)
    }

    private var sharedBoards: [CloudBoard] {
        cloudWorkspace.boards.filter { !$0.isPersonal }
    }

    var body: some View {
        content
            .shimmerRefreshable {
                await cloudWorkspace.refreshBoards()
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Boards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { boardsToolbar }
            .task {
                if cloudWorkspace.boards.isEmpty {
                    await cloudWorkspace.refreshBoards()
                }
            }
            .sheet(isPresented: $showCreateSheet) {
                CreateBoardSheet { name, visibility in
                    let created = try await cloudWorkspace.createBoard(name: name, visibility: visibility)
                    navigation.showBoard(created.id)
                }
            }
    }

    @ToolbarContentBuilder
    private var boardsToolbar: some ToolbarContent {
        HomeLeadingToolbar()
        if connection.canWriteWorkspace {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Create board")
            }
        }
        HomeSwitchToolbarItem()
    }

    @ViewBuilder
    private var content: some View {
        if cloudWorkspace.isLoadingBoards && cloudWorkspace.boards.isEmpty {
            ScrollView {
                SkeletonRows(count: 6)
                    .padding(14)
            }
        } else if let error = cloudWorkspace.boardsError, cloudWorkspace.boards.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.jazSystem(24, weight: .medium))
                    .foregroundStyle(JazTheme.danger)
                Text("Could not load boards")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    Task { await cloudWorkspace.refreshBoards() }
                }
                .font(JazFont.ui(13, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if cloudWorkspace.boards.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "rectangle.3.group")
                    .font(.jazSystem(26, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Text("No boards yet")
                    .font(JazFont.ui(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text("Live widgets from your Cloud routines appear on boards.")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                if connection.canWriteWorkspace {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Text("Create board")
                            .font(JazFont.ui(13, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if !personalBoards.isEmpty {
                        boardSection(title: "Personal", boards: personalBoards)
                    }
                    if !sharedBoards.isEmpty {
                        boardSection(title: "Team & Shared", boards: sharedBoards)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private func boardSection(title: String, boards: [CloudBoard]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.jazSystem(13, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 4)

            VStack(spacing: 8) {
                ForEach(boards) { board in
                    boardRow(board)
                }
            }
        }
    }

    private func boardRow(_ board: CloudBoard) -> some View {
        let isSelected: Bool = if case let .board(id) = navigation.route { id == board.id } else { false }
        return Button {
            navigation.showBoard(board.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: visibilityIcon(for: board))
                    .font(.jazSystem(15, weight: .medium))
                    .foregroundStyle(isSelected ? JazTheme.primary : JazTheme.ink2)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? JazTheme.primarySoft : JazTheme.surface2)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(board.name)
                        .font(JazFont.ui(15, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)

                    Text(subtitle(for: board))
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.jazSystem(11, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                    .fill(isSelected ? JazTheme.surface2 : JazTheme.surface)
            )
            .overlay {
                RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                    .strokeBorder(isSelected ? JazTheme.primary.opacity(0.45) : JazTheme.borderDim, lineWidth: 1)
            }
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func visibilityIcon(for board: CloudBoard) -> String {
        switch board.visibility.lowercased() {
        case "team": "person.2"
        case "selected": "person.crop.circle.badge.checkmark"
        default: "lock"
        }
    }

    private func subtitle(for board: CloudBoard) -> String {
        var parts = [board.visibilityLabel]
        if !board.isPersonal, let owner = board.ownerDisplayName?.trimmed.nilIfEmpty {
            parts.append(owner)
        }
        let relative = RelativeTime.string(from: board.updatedAt)
        if !relative.isEmpty {
            parts.append(relative)
        }
        return parts.joined(separator: " · ")
    }
}

private struct CreateBoardSheet: View {
    @Environment(\.dismiss) private var dismiss

    let onCreate: (String, String) async throws -> Void

    @State private var name = ""
    @State private var visibility = "private"
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Board") {
                    TextField("Name (e.g. Ops Dashboard)", text: $name)
                        .autocorrectionDisabled()
                    Picker("Visibility", selection: $visibility) {
                        Text("Personal").tag("private")
                        Text("Team").tag("team")
                    }
                }

                if let error {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Creating…" : "Create") {
                        Task { await create() }
                    }
                    .disabled(saving || name.trimmed.isEmpty)
                }
            }
        }
    }

    private func create() async {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await onCreate(trimmed, visibility)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
