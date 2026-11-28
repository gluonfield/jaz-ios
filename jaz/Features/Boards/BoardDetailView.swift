import SwiftUI

struct BoardDetailView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(AppLibraryStore.self) private var library

    let boardID: String

    private var detail: BoardView? {
        library.boards[boardID]
    }

    private var canEditBoard: Bool {
        connection.canWriteWorkspace && detail?.app.canEditBoard == true
    }

    private var fallbackBoard: PublishedApp? {
        library.app(id: boardID)
    }

    private var isLoading: Bool {
        library.isLoadingBoard(id: boardID)
    }

    private var error: String? {
        library.boardError(id: boardID)
    }

    var body: some View {
        content
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle(detail?.app.title ?? fallbackBoard?.title ?? "Board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await library.loadBoard(id: boardID, force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                    .accessibilityLabel("Refresh board")
                }
            }
            .task(id: boardID) {
                await library.loadBoard(id: boardID)
            }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && detail == nil {
            ScrollView {
                SkeletonRows(count: 4)
                    .padding(14)
            }
        } else if let error, detail == nil {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.jazSystem(24, weight: .medium))
                    .foregroundStyle(JazTheme.danger)
                Text("Could not load board")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    Task { await library.loadBoard(id: boardID, force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let detail {
            if detail.layout.tiles.isEmpty {
                ScrollView {
                    VStack(spacing: 10) {
                        Image(systemName: "square.grid.2x2")
                            .font(.jazSystem(26, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                        Text("No tiles yet")
                            .font(JazFont.ui(15, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Text("Apps and routine tiles pinned to this board appear here.")
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink3)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 80)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity)
                }
                .shimmerRefreshable {
                    await library.loadBoard(id: boardID, force: true)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(detail.layout.tiles) { item in
                            BoardTileCard(
                                boardID: boardID,
                                item: item,
                                canRunLoop: canEditBoard,
                                repository: connection.appLibraryRepository
                            )
                            // A new version is a new page, with what that version declares.
                            .id(item.currentVersion)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 780)
                    .frame(maxWidth: .infinity)
                }
                .shimmerRefreshable {
                    await library.loadBoard(id: boardID, force: true)
                }
            }
        } else {
            Color.clear
        }
    }
}

private struct BoardTileCard: View {
    @Environment(AppLibraryStore.self) private var library
    @Environment(ToastStore.self) private var toasts

    let boardID: String
    let item: BoardTile
    let canRunLoop: Bool

    @State private var widgetHeight: CGFloat = 220
    @State private var renderError: String?
    /// What answers the tile's `window.jaz`, as when its app is opened. A
    /// widget from an older Cloud board is no published app and has none.
    @State private var bridge: AppBridgeHost?

    init(boardID: String, item: BoardTile, canRunLoop: Bool, repository: (any AppLibraryRepository)?) {
        self.boardID = boardID
        self.item = item
        self.canRunLoop = canRunLoop
        let host = item.legacyWidgetID == nil ? AppBridgeHost(app: item.app, repository: repository) : nil
        _bridge = State(initialValue: host)
    }

    private var isRunningLoop: Bool {
        guard let loopID = item.loopID else { return false }
        return item.isRunning || library.runningLoopIDs.contains(loopID)
    }

    private var statusColor: Color {
        if item.hasFailed {
            return JazTheme.danger
        }
        return item.currentVersion > 0 ? JazTheme.primary : JazTheme.ink3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
                .overlay(JazTheme.borderDim)
            bodyContent
        }
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay {
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.app.title)
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                Text(metadataLabel)
                    .font(JazFont.ui(11))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if canRunLoop, let loopID = item.loopID {
                Button {
                    Task {
                        if let error = await library.runTileLoop(loopID: loopID, boardID: boardID) {
                            toasts.show(error, style: .danger)
                        } else {
                            toasts.show("Run queued")
                        }
                    }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.jazSystem(12, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .liveShimmer(active: isRunningLoop, color: JazTheme.primary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRunningLoop)
                .accessibilityLabel("Run \(item.app.title)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var bodyContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let lastError = item.lastError?.trimmed, !lastError.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.jazSystem(12))
                        .foregroundStyle(JazTheme.danger)
                    Text(lastError)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(3)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(JazTheme.dangerSoft)
            }

            if let source = item.contentSource {
                tileContent(source)
                    .confirmsSharedWrites(of: bridge)
            } else {
                Text(item.loopID != nil ? "Waiting for first run." : "Not published yet.")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .padding(14)
            }
        }
    }

    @ViewBuilder
    private func tileContent(_ source: AppContentSource) -> some View {
        switch library.contents[source] {
        case let .loaded(.html(html)):
            VStack(alignment: .leading, spacing: 0) {
                ArtifactWebView(
                    code: html,
                    error: $renderError,
                    contentInset: 12,
                    sandboxedNavigation: true,
                    appBridge: bridge,
                    onHeightChange: { measured in
                        guard measured > 0 else { return }
                        let clamped = min(max(measured + 28, 120), 560)
                        if abs(clamped - widgetHeight) > 4 {
                            widgetHeight = clamped
                        }
                    }
                )
                .frame(height: widgetHeight)

                if let renderError, !renderError.isEmpty {
                    Text(renderError)
                        .font(JazFont.ui(11))
                        .foregroundStyle(JazTheme.danger)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                }
            }
        case let .loaded(.markdown(markdown)):
            MarkdownText(text: markdown, fontSize: 13)
                .environment(\.markdownArtifactMode, .live)
                .padding(14)
        case let .failed(message):
            VStack(spacing: 8) {
                Text(message)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    Task { await library.loadContent(source) }
                }
                .font(JazFont.ui(12, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 110)
            .padding(14)
        case .loading, nil:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 110)
        }
    }

    private var metadataLabel: String {
        if item.currentVersion <= 0 {
            return "Not rendered yet"
        }
        var parts = ["v\(item.currentVersion)"]
        let relative = RelativeTime.string(from: item.app.updatedAt ?? item.loop?.lastRunAt)
        if !relative.isEmpty {
            parts.append(relative)
        }
        return parts.joined(separator: " · ")
    }
}
