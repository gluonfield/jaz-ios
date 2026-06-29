import SwiftUI

struct FeedView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var markingIDs: Set<String> = []
    @State private var actionError: String?

    var body: some View {
        content
            .jazScrollEdgeFade(top: 92)
            .background(JazTheme.bg.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                header
            }
            .task {
                if sessionStore.feedItems.isEmpty {
                    await sessionStore.refreshFeed()
                }
            }
            .alert("Feed action failed", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )) {
                Button("OK", role: .cancel) { actionError = nil }
            } message: {
                Text(actionError ?? "")
            }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if horizontalSizeClass == .compact {
                Button {
                    navigation.route = nil
                } label: {
                    CircularChromeButton(systemImage: "chevron.left")
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Back to thread list")
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Feed")
                    .font(.jazSystem(17, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(countLabel)
                    .font(.jazSystem(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }

            Spacer(minLength: 12)

            Button {
                Task { await sessionStore.refreshFeed() }
            } label: {
                CircularChromeButton(systemImage: "arrow.clockwise")
            }
            .disabled(sessionStore.isLoadingFeed)
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Refresh feed")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var content: some View {
        if sessionStore.isLoadingFeed && sessionStore.feedItems.isEmpty {
            ScrollView {
                SkeletonRows(count: 7)
                    .padding(18)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
            }
            .refreshable {
                await sessionStore.refreshFeed()
            }
        } else if let error = sessionStore.feedError, sessionStore.feedItems.isEmpty {
            feedStatus(
                icon: "wifi.exclamationmark",
                tint: JazTheme.danger,
                title: "Could not load feed",
                detail: error,
                actionTitle: "Retry",
                action: { Task { await sessionStore.refreshFeed() } }
            )
        } else if sessionStore.feedItems.isEmpty {
            feedStatus(
                icon: "tray",
                tint: JazTheme.ink3,
                title: "You're all caught up",
                detail: "New replies across your threads will collect here."
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(sessionStore.feedItems) { item in
                        FeedThreadRow(
                            item: item,
                            marking: markingIDs.contains(item.id),
                            onOpen: { open(item.id) },
                            onDone: { markDone(item.id) }
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .refreshable {
                await sessionStore.refreshFeed()
            }
        }
    }

    private var countLabel: String {
        if sessionStore.isLoadingFeed && sessionStore.feedItems.isEmpty {
            return "Loading"
        }
        let count = sessionStore.feedItems.count
        return "\(count) unread \(count == 1 ? "thread" : "threads")"
    }

    private func feedStatus(
        icon: String,
        tint: Color,
        title: String,
        detail: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.jazSystem(25, weight: .medium))
                .foregroundStyle(tint)
            Text(title)
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(detail)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(action: action) {
                    Label(actionTitle, systemImage: "arrow.clockwise")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.top, 2)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func open(_ sessionID: String) {
        Task { _ = await sessionStore.markThreadSeen(sessionID: sessionID) }
        navigation.selectSession(sessionID)
    }

    private func markDone(_ sessionID: String) {
        guard !markingIDs.contains(sessionID) else { return }
        markingIDs.insert(sessionID)
        Task {
            actionError = await sessionStore.markThreadSeen(sessionID: sessionID)
            markingIDs.remove(sessionID)
        }
    }
}

private struct FeedThreadRow: View {
    var item: FeedItem
    var marking: Bool
    var onOpen: () -> Void
    var onDone: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onOpen) {
                rowContent
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Open thread \(item.displayTitle)")

            Button(action: onDone) {
                Group {
                    if marking {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.primary)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.jazSystem(13, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                    }
                }
                .frame(width: 40, height: 40)
                .background(Circle().fill(JazTheme.surface2))
            }
            .disabled(marking)
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Mark thread read")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusPanel, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusPanel, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .contextMenu {
            Button(action: onOpen) {
                Label("Open thread", systemImage: "bubble.left.and.text.bubble.right")
            }
            Button(action: onDone) {
                Label("Mark read", systemImage: "checkmark")
            }
            .disabled(marking)
        }
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 10) {
            if item.parentID != nil {
                Image(systemName: "arrow.turn.down.right")
                    .font(.jazSystem(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 12)
                    .padding(.top, 3)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(item.displayTitle)
                        .font(JazFont.ui(14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(RelativeTime.string(from: item.lastMessage.createdAt))
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .monospacedDigit()
                }

                Text(snippet)
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private var snippet: String {
        let text = item.lastMessage.text?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        if !text.isEmpty {
            return text
        }
        let toolText = (item.lastMessage.tools ?? [])
            .compactMap { ($0.detail ?? $0.name)?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        if !toolText.isEmpty {
            return toolText
        }
        return "No text - open the thread to see tool activity."
    }
}
