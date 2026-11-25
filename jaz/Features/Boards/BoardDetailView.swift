import SwiftUI

struct BoardDetailView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace

    let boardID: String

    private var detail: CloudBoardDetail? {
        cloudWorkspace.boardDetails[boardID]
    }

    private var canEditBoard: Bool {
        connection.canWriteWorkspace && (detail?.board.canEdit ?? true)
    }

    private var fallbackBoard: CloudBoard? {
        cloudWorkspace.boards.first { $0.id == boardID }
    }

    private var isLoading: Bool {
        cloudWorkspace.loadingBoardIDs.contains(boardID)
    }

    private var error: String? {
        cloudWorkspace.boardDetailErrors[boardID]
    }

    var body: some View {
        content
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle(detail?.board.name ?? fallbackBoard?.name ?? "Board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await cloudWorkspace.loadBoard(id: boardID, force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                    .accessibilityLabel("Refresh board")
                }
            }
            .task(id: boardID) {
                await cloudWorkspace.loadBoard(id: boardID)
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
                    Task { await cloudWorkspace.loadBoard(id: boardID, force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let detail {
            if detail.items.isEmpty {
                ScrollView {
                    VStack(spacing: 10) {
                        Image(systemName: "square.grid.2x2")
                            .font(.jazSystem(26, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                        Text("No widgets yet")
                            .font(JazFont.ui(15, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Text("Widgets pinned from Cloud loops and agents appear here.")
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink3)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 80)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity)
                }
                .shimmerRefreshable {
                    await cloudWorkspace.loadBoard(id: boardID, force: true)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(detail.items) { item in
                            BoardWidgetCard(boardID: boardID, item: item, canRunLoop: canEditBoard)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 780)
                    .frame(maxWidth: .infinity)
                }
                .shimmerRefreshable {
                    await cloudWorkspace.loadBoard(id: boardID, force: true)
                }
            }
        } else {
            Color.clear
        }
    }
}

private struct BoardWidgetCard: View {
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(ToastStore.self) private var toasts

    let boardID: String
    let item: CloudBoardItem
    var canRunLoop = true

    @State private var widgetHeight: CGFloat = 220
    @State private var renderError: String?

    private var cacheKey: String {
        cloudWorkspace.widgetCacheKey(id: item.widgetID, version: item.currentVersion)
    }

    private var html: String? {
        cloudWorkspace.widgetHTML[cacheKey]
    }

    private var loadError: String? {
        cloudWorkspace.widgetErrors[cacheKey]
    }

    private var isLoadingHTML: Bool {
        cloudWorkspace.loadingWidgetKeys.contains(cacheKey)
    }

    private var isRunningLoop: Bool {
        guard !item.loopID.isEmpty else { return false }
        return item.isRunning || cloudWorkspace.runningLoopIDs.contains(item.loopID)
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
        .task(id: cacheKey) {
            guard item.currentVersion > 0, html == nil else { return }
            await cloudWorkspace.loadWidgetHTML(widgetID: item.widgetID, version: item.currentVersion)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                Text(metadataLabel)
                    .font(JazFont.ui(11))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if canRunLoop, !item.loopID.isEmpty {
                Button {
                    Task {
                        if let error = await cloudWorkspace.runWidgetLoop(loopID: item.loopID, boardID: boardID) {
                            toasts.show(error, style: .danger)
                        } else {
                            toasts.show("Widget run queued")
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
                .accessibilityLabel("Run \(item.title)")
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

            if item.currentVersion <= 0 {
                Text("Waiting for first run.")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .padding(14)
            } else if let html {
                ArtifactWebView(
                    code: html,
                    error: $renderError,
                    contentInset: 12,
                    sandboxedNavigation: true,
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
            } else if let loadError {
                VStack(spacing: 8) {
                    Text(loadError)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .multilineTextAlignment(.center)
                    Button("Retry") {
                        Task {
                            await cloudWorkspace.loadWidgetHTML(
                                widgetID: item.widgetID,
                                version: item.currentVersion,
                                force: true
                            )
                        }
                    }
                    .font(JazFont.ui(12, weight: .semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 110)
                .padding(14)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 110)
                    .opacity(isLoadingHTML ? 1 : 0.6)
            }
        }
    }

    private var metadataLabel: String {
        if item.currentVersion <= 0 {
            return "Not rendered yet"
        }
        var parts = ["v\(item.currentVersion)"]
        let relative = RelativeTime.string(from: item.widgetUpdatedAt ?? item.loopLastRunAt)
        if !relative.isEmpty {
            parts.append(relative)
        }
        return parts.joined(separator: " · ")
    }
}
