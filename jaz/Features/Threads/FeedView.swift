import SwiftUI

struct FeedView: View {
    @Environment(FeedStore.self) private var feedStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams
    @Environment(NavigationStore.self) private var navigation

    @State private var expandedID: String?
    @State private var actionError: String?

    var body: some View {
        content
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Feed")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if feedStore.items.isEmpty {
                    await feedStore.refresh()
                }
            }
            .task(id: expandedID) {
                guard let expandedID else { return }
                await sessionStore.loadThread(id: expandedID)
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

    @ViewBuilder
    private var content: some View {
        if feedStore.isLoading && feedStore.items.isEmpty {
            ScrollView {
                SkeletonRows(count: 5)
                    .padding(18)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
            }
        } else if let error = feedStore.error, feedStore.items.isEmpty {
            feedStatus(
                icon: "wifi.exclamationmark",
                tint: JazTheme.danger,
                title: "Could not load feed",
                detail: error
            )
        } else if feedStore.items.isEmpty {
            feedStatus(
                icon: "tray",
                tint: JazTheme.ink3,
                title: "You're all caught up",
                detail: "New replies across your threads will collect here."
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(feedStore.items) { item in
                        let expanded = expandedID == item.id
                        let detail = sessionStore.details[item.id]
                        FeedThreadRow(
                            item: item,
                            expanded: expanded,
                            busy: feedStore.busyIDs.contains(item.id),
                            detail: detail,
                            detailError: sessionStore.detailErrors[item.id],
                            loadingDetail: expanded && detail == nil && sessionStore.detailErrors[item.id] == nil,
                            running: isRunning(detail),
                            fileRoot: fileRoot(for: detail?.session),
                            onToggle: { toggle(item.id) },
                            onOpenThread: { navigation.selectSession(item.id) },
                            onDone: { markDone(item.id) },
                            onArchive: { archive(item.id) },
                            onSend: { text, planRequested, attachments in
                                sendReply(
                                    sessionID: item.id,
                                    running: isRunning(detail),
                                    text: text,
                                    planRequested: planRequested,
                                    attachments: attachments
                                )
                            }
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private func feedStatus(
        icon: String,
        tint: Color,
        title: String,
        detail: String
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
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggle(_ sessionID: String) {
        expandedID = expandedID == sessionID ? nil : sessionID
    }

    private func markDone(_ sessionID: String) {
        guard !feedStore.busyIDs.contains(sessionID) else { return }
        Task {
            actionError = await feedStore.markSeen(sessionID: sessionID)
            if actionError == nil, expandedID == sessionID {
                expandedID = nil
            }
        }
    }

    private func archive(_ sessionID: String) {
        guard !feedStore.busyIDs.contains(sessionID) else { return }
        Task {
            actionError = await feedStore.archive(sessionID: sessionID)
            if actionError == nil, expandedID == sessionID {
                expandedID = nil
            }
        }
    }

    private func sendReply(
        sessionID: String,
        running: Bool,
        text: String,
        planRequested: Bool,
        attachments: [AttachmentUpload]
    ) {
        Task {
            if let seenError = await feedStore.markSeen(sessionID: sessionID) {
                actionError = seenError
                return
            }

            if running {
                actionError = await sessionStore.queuePrompt(
                    sessionID: sessionID,
                    text: text,
                    planRequested: planRequested,
                    attachments: attachments
                )
            } else {
                streams.sendMessage(
                    sessionID: sessionID,
                    text: text,
                    planRequested: planRequested,
                    attachments: attachments
                )
            }

            if expandedID == sessionID {
                expandedID = nil
            }
        }
    }

    private func isRunning(_ detail: ThreadDetail?) -> Bool {
        let status = detail?.session.status.trimmed.lowercased() ?? ""
        let acpState = detail?.acpState?.trimmed.lowercased() ?? ""
        return status == "running" || acpState == "running" || acpState == "starting"
    }

    private func fileRoot(for session: JazSession?) -> String? {
        if let cwd = session?.runtimeRef?.cwd?.trimmed, !cwd.isEmpty {
            return cwd
        }
        if let projectPath = session?.runtimeRef?.projectPath?.trimmed, !projectPath.isEmpty {
            return projectPath
        }
        return nil
    }
}

private struct FeedThreadRow: View {
    var item: FeedItem
    var expanded: Bool
    var busy: Bool
    var detail: ThreadDetail?
    var detailError: String?
    var loadingDetail: Bool
    var running: Bool
    var fileRoot: String?
    var onToggle: () -> Void
    var onOpenThread: () -> Void
    var onDone: () -> Void
    var onArchive: () -> Void
    var onSend: (String, Bool, [AttachmentUpload]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if expanded {
                expandedContent
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            actions
        }
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusPanel, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusPanel, style: .continuous)
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusPanel, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: expanded)
        .contextMenu {
            Button(action: onOpenThread) {
                Label("Open thread", systemImage: "arrow.up.right")
            }
            Button(action: onDone) {
                Label("Mark read", systemImage: "checkmark")
            }
            .disabled(busy)
            Button(role: .destructive, action: onArchive) {
                Label("Archive", systemImage: "archivebox")
            }
            .disabled(busy)
        }
    }

    private var header: some View {
        Button(action: onToggle) {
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

                    if !expanded {
                        Text(snippet)
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink2)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Button(action: onOpenThread) {
                    Image(systemName: "arrow.up.right")
                        .font(.jazSystem(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(JazTheme.surface2))
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Open thread")
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Collapse thread preview" : "Expand thread preview")
    }

    @ViewBuilder
    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if loadingDetail {
                SkeletonRows(count: 3)
                    .padding(.top, 2)
            } else if let detailError {
                Text(detailError)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let detail {
                let messages = previewMessages(from: detail)
                if messages.isEmpty {
                    Text("No recent messages to preview.")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(messages) { message in
                            FeedPreviewMessage(message: message)
                        }
                    }
                }

                ChatComposer(
                    sessionID: item.id,
                    fileRoot: fileRoot,
                    running: running,
                    planAvailable: true,
                    draftKey: "feed:\(item.id)",
                    horizontalPadding: 0,
                    topPadding: 0,
                    onSend: onSend,
                    onCancel: {}
                )
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(JazTheme.surface2)
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Spacer()

            Button(action: onDone) {
                actionIcon(systemImage: "checkmark")
            }
            .disabled(busy)
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Mark thread read")

            Button(role: .destructive, action: onArchive) {
                actionIcon(systemImage: "archivebox")
            }
            .disabled(busy)
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Archive thread")
        }
        .padding(.horizontal, 8)
        .padding(.top, expanded ? 8 : 0)
        .padding(.bottom, 8)
        .background(expanded ? JazTheme.surface2 : JazTheme.surface)
    }

    private func actionIcon(systemImage: String) -> some View {
        Group {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(JazTheme.primary)
            } else {
                Image(systemName: systemImage)
                    .font(.jazSystem(13, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
            }
        }
        .frame(width: 36, height: 36)
        .background(Circle().fill(JazTheme.surface))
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

    private func previewMessages(from detail: ThreadDetail) -> [ChatMessage] {
        guard let latestUserAt = detail.latestUserMessage?.date else {
            return Array(detail.messages.suffix(4))
        }
        let messages = detail.messages.filter { message in
            guard let date = ISODate.parse(message.createdAt) else { return false }
            return date >= latestUserAt
        }
        return Array((messages.isEmpty ? detail.messages : messages).suffix(6))
    }
}

private struct FeedPreviewMessage: View {
    var message: ChatMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(roleLabel)
                .font(JazFont.mono(10, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .textCase(.uppercase)
            Text(text)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink2)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(message.role == "user" ? JazTheme.surface : JazTheme.bg)
        )
    }

    private var roleLabel: String {
        message.role.isEmpty ? "message" : message.role
    }

    private var text: String {
        let textBlocks = message.blocks
            .filter { $0.type == "text" }
            .compactMap { $0.text?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        if !textBlocks.isEmpty { return textBlocks }
        if !message.content.trimmed.isEmpty { return message.content.trimmed }
        let toolText = message.blocks
            .filter { $0.type == "tool" }
            .compactMap { ($0.result ?? $0.text ?? $0.name)?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        if !toolText.isEmpty { return toolText }
        if let reasoning = message.reasoning?.trimmed, !reasoning.isEmpty {
            return reasoning
        }
        return "No text."
    }
}
