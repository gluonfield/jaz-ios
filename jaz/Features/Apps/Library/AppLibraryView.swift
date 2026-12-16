import SwiftUI

/// The Artifacts library, opened from the home menu: every published app of
/// the connected server, local or Cloud. Pages and documents list under
/// Artifacts and boards under Boards; all of them open the same way.
struct AppLibraryView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(AppLibraryStore.self) private var library
    @Environment(NavigationStore.self) private var navigation

    @State private var tab = AppLibraryTab.apps
    @State private var query = ""
    @State private var kind: AppKind?
    @State private var creatingBoard = false

    private static let columns = [GridItem(.adaptive(minimum: 156, maximum: 280), spacing: 12, alignment: .top)]

    private var listed: [PublishedApp] {
        library.apps.filter(tab.holds)
    }

    private var shelves: [AppShelf] {
        AppShelf.shelves(of: listed, kind: tab == .apps ? kind : nil, query: query)
    }

    /// What the tab lists, as its search and notices name it.
    private var listing: String {
        tab.title.lowercased()
    }

    var body: some View {
        content
            .jazTopEdgeFade()
            .safeAreaBar(edge: .top, spacing: 0) {
                Picker("Section", selection: $tab) {
                    ForEach(AppLibraryTab.allCases, id: \.self) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Artifacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if tab == .boards, connection.canWriteWorkspace {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            creatingBoard = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("New board")
                    }
                }
            }
            .task {
                await library.refresh()
            }
            .sheet(isPresented: $creatingBoard) {
                CreateBoardSheet(offersTeam: connection.isCloud) { name, visibility in
                    let created = try await library.createBoard(name: name, visibility: visibility)
                    navigation.showPublishedApp(created.id)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !listed.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if tab == .apps {
                        kindFilter
                    }
                    if shelves.isEmpty {
                        AppLibraryNotice(
                            systemImage: "magnifyingglass",
                            title: "No matches",
                            detail: tab == .apps ? "Try a different search or filter." : "Try a different search."
                        )
                        .padding(.top, 56)
                    }
                    ForEach(shelves) { shelf in
                        VStack(alignment: .leading, spacing: 10) {
                            if let title = shelf.title {
                                Text(title)
                                    .font(.jazSystem(13, weight: .semibold))
                                    .foregroundStyle(JazTheme.ink3)
                                    .padding(.horizontal, 2)
                            }
                            LazyVGrid(columns: Self.columns, spacing: 12) {
                                ForEach(shelf.apps) { app in
                                    Button {
                                        navigation.showPublishedApp(app.id)
                                    } label: {
                                        AppLibraryCard(app: app, isSelected: navigation.route == .publishedApp(app.id))
                                    }
                                    .buttonStyle(PressableButtonStyle(pressedScale: 0.98))
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            // Each tab starts at its own top.
            .id(tab)
            .searchable(text: $query, prompt: "Search \(listing)")
            .shimmerRefreshable {
                await library.refresh()
            }
        } else if let error = library.error {
            AppLibraryNotice(systemImage: "wifi.exclamationmark", title: "Couldn’t load \(listing)", detail: error) {
                Button("Try again") {
                    Task { await library.refresh() }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxHeight: .infinity)
        } else if library.hasLoaded {
            emptyNotice
                .frame(maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: Self.columns, spacing: 12) {
                    ForEach(0..<6, id: \.self) { _ in
                        AppLibraryCardSkeleton()
                    }
                }
                .liveShimmer(color: JazTheme.surface2)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .accessibilityLabel("Loading \(listing)")
        }
    }

    /// The tab with nothing in it yet, and how its first entry gets there.
    @ViewBuilder
    private var emptyNotice: some View {
        switch tab {
        case .apps:
            AppLibraryNotice(
                systemImage: "square.grid.2x2",
                title: "No artifacts yet",
                detail: "Save a widget or document as an artifact from a chat."
            )
        case .boards:
            AppLibraryNotice(
                systemImage: "rectangle.3.group",
                title: "No boards yet",
                detail: "Gather apps on a board to see them side by side."
            ) {
                if connection.canWriteWorkspace {
                    Button("New board") {
                        creatingBoard = true
                    }
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                }
            }
        }
    }

    /// Every app that runs or reads, or one kind of them.
    private var kindFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                kindChip(nil, title: "All")
                kindChip(.artifact, title: "Interactive")
                kindChip(.document, title: "Documents")
            }
            .padding(.horizontal, 16)
        }
        // A scroll view inside the list keeps its own edge effect.
        .scrollEdgeEffectHidden(true, for: .top)
        .padding(.horizontal, -16)
    }

    private func kindChip(_ value: AppKind?, title: String) -> some View {
        let selected = kind == value
        return Button {
            kind = value
        } label: {
            Text(title)
                .font(JazFont.ui(13, weight: .medium))
                .foregroundStyle(selected ? JazTheme.onPrimary : JazTheme.ink2)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(Capsule().fill(selected ? JazTheme.primary : JazTheme.surface))
                .overlay {
                    Capsule().strokeBorder(selected ? .clear : JazTheme.borderDim, lineWidth: 0.5)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The library with nothing to list: empty, unreachable or filtered out.
private struct AppLibraryNotice<Action: View>: View {
    var systemImage: String
    var title: String
    var detail: String
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.jazSystem(24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
                .padding(.bottom, 2)
            Text(title)
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(detail)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
            action
                .padding(.top, 4)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }
}

extension AppLibraryNotice where Action == EmptyView {
    init(systemImage: String, title: String, detail: String) {
        self.init(systemImage: systemImage, title: title, detail: detail) { EmptyView() }
    }
}
