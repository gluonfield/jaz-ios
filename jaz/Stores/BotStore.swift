import Foundation
import Observation

@MainActor
@Observable
final class BotStore {
    private let connection: ConnectionStore
    private let sessions: SessionStore
    private let toasts: ToastStore

    private(set) var bots: [Bot] = []
    private(set) var hasLoaded = false
    private(set) var error: String?
    private(set) var pendingPosts: [String: [PendingGroupPost]] = [:]
    /// The threads each bot started, as last loaded. A chat's events say
    /// when a thread starts or stops, but its page of them can be too short
    /// to reach back to a thread that has run a long while.
    private(set) var sideChats: [String: [JazSession]] = [:]
    /// Each bot's panel, made when first asked for. Views observe a panel
    /// itself, so making one while drawing changes nothing they read.
    @ObservationIgnored private var panels: [String: BotPanel] = [:]
    private var refreshInFlight = false

    init(connection: ConnectionStore, sessions: SessionStore, toasts: ToastStore) {
        self.connection = connection
        self.sessions = sessions
        self.toasts = toasts
    }

    var pinned: [Bot] {
        BotDirectory.pinned(bots)
    }

    var unpinned: [Bot] {
        BotDirectory.unpinned(bots)
    }

    var hasUnread: Bool {
        bots.contains(where: \.unread)
    }

    var anyWorking: Bool {
        bots.contains(where: \.isWorking)
    }

    func bot(_ id: String) -> Bot? {
        bots.first { $0.id == id }
    }

    /// Quiet on failure: the chat's own events still say what they can.
    func loadSideChats(of botID: String) async {
        guard let threads = try? await connection.repository?.botSideChats(botID: botID),
              sideChats[botID] != threads else {
            return
        }
        sideChats[botID] = threads
    }

    func avatars(for bot: Bot) -> [BotAvatar] {
        BotDirectory.avatars(for: bot, in: bots)
    }

    func refresh() async {
        guard let repository = connection.repository else {
            error = APIError.missingRepository.localizedDescription
            return
        }
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer {
            refreshInFlight = false
        }
        // Polling repeats the same answer; assigning it anyway would redraw
        // every view that reads the list.
        do {
            let loaded = try await repository.listBots()
            if loaded != bots {
                bots = loaded
            }
            if error != nil {
                error = nil
            }
            if !hasLoaded {
                hasLoaded = true
            }
        } catch {
            if self.error != error.localizedDescription {
                self.error = error.localizedDescription
            }
        }
    }

    /// Refreshes the list now and then every `seconds`: faces and unread
    /// marks stay current, quickly while a bot works and every 2s in an open
    /// group, as on the desktop.
    func keepCurrent(every seconds: Double) async {
        await repeatUntilCancelled(every: seconds, refresh)
    }

    func panel(_ botID: String) -> BotPanel {
        if let panel = panels[botID] {
            return panel
        }
        let panel = BotPanel(botID: botID, connection: connection, toasts: toasts) { [weak self] in
            await self?.refresh()
        }
        panels[botID] = panel
        return panel
    }

    func createBot() async -> Bot? {
        guard let bot = await request("Couldn't create a bot", {
            try await $0.createBot(CreateBotRequest(name: "New bot", avatar: .random()))
        }) else { return nil }
        bots.insert(bot, at: 0)
        return bot
    }

    func createGroup(name: String, members: [String]) async -> Bot? {
        guard let group = await request("Couldn't create the group", {
            try await $0.createBotGroup(CreateBotGroupRequest(name: name, members: members))
        }) else { return nil }
        bots.insert(group, at: 0)
        return group
    }

    func update(_ id: String, _ patch: BotPatch) async {
        guard let updated = await request("Couldn't update \(name(of: id))", {
            try await $0.updateBot(id: id, patch: patch)
        }), let index = bots.firstIndex(where: { $0.id == updated.id }) else { return }
        bots[index] = updated
    }

    func rename(_ id: String, to name: String) async {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty, trimmed != bot(id)?.name else { return }
        await update(id, BotPatch(name: trimmed))
    }

    func setPinned(_ id: String, pinned: Bool) async {
        let ids = BotDirectory.pinOrder(bots, setting: id, pinned: pinned)
        for index in bots.indices {
            bots[index].pinned = ids.firstIndex(of: bots[index].id).map { $0 + 1 }
        }
        if await request("Couldn't update pins", { try await $0.setBotPins(ids: ids) }) == nil {
            await refresh()
        }
    }

    func delete(_ id: String) async -> Bool {
        guard await request("Couldn't delete \(name(of: id))", { try await $0.deleteBot(id: id) }) != nil else {
            return false
        }
        bots.removeAll { $0.id == id }
        // The backend drops a deleted bot from every group it was in.
        for index in bots.indices where bots[index].members?.contains(id) == true {
            bots[index].members?.removeAll { $0 == id }
        }
        panels[id] = nil
        sideChats[id] = nil
        return true
    }

    func markSeen(_ id: String) async {
        guard let index = bots.firstIndex(where: { $0.id == id }), bots[index].unread else { return }
        bots[index].unread = false
        guard connection.canWriteWorkspace, let repository = connection.repository else { return }
        _ = try? await repository.markThreadSeen(id: id)
    }

    /// Posts to a group: uploads the files to the group thread, then hands
    /// the post to the room, which routes it to the members it mentions.
    func postToGroup(_ groupID: String, text: String, attachments: [AttachmentUpload]) async {
        guard connection.canWriteWorkspace else {
            toasts.show(ConnectionStore.viewerReadOnlyMessage, style: .danger)
            return
        }
        let post = PendingGroupPost(
            text: text,
            attachments: attachments,
            sentAt: .now,
            afterSeq: sessions.details[groupID]?.resumeSeq ?? 0
        )
        // Photos show from the phone while they upload.
        for attachment in attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: groupID)
        }
        pendingPosts[groupID, default: []].append(post)
        defer {
            pendingPosts[groupID]?.removeAll { $0.id == post.id }
        }
        guard let uploaded = await request("Couldn't send", { try await $0.uploadAttachments(attachments, sessionID: groupID) }) else {
            return
        }
        if let index = pendingPosts[groupID]?.firstIndex(where: { $0.id == post.id }) {
            pendingPosts[groupID]?[index].uploaded = uploaded
        }
        guard await request("Couldn't send", {
            try await $0.postGroupMessage(groupID: groupID, request: GroupMessageRequest(text: text, attachmentIDs: uploaded.map(\.id)))
        }) != nil else {
            return
        }
        // The post goes once its rise from the composer is over, so its entry
        // keeps one identity all the way in; meanwhile its copy, from the
        // event stream or the reload, takes the entry over.
        try? await Task.sleep(for: SentMessageMotion.remaining(since: post.sentAt))
        await sessions.loadThread(id: groupID, force: true)
    }

    func reset() {
        bots = []
        hasLoaded = false
        error = nil
        pendingPosts = [:]
        sideChats = [:]
        panels = [:]
    }

    /// Runs one request against the backend; a failure shows as a toast and
    /// returns nil.
    private func request<T>(_ failure: String, _ body: (any SessionRepository) async throws -> T) async -> T? {
        guard connection.canWriteWorkspace else {
            toasts.show(ConnectionStore.viewerReadOnlyMessage, style: .danger)
            return nil
        }
        guard let repository = connection.repository else { return nil }
        do {
            return try await body(repository)
        } catch {
            toasts.show("\(failure): \(error.localizedDescription)", style: .danger)
            return nil
        }
    }

    private func name(of id: String) -> String {
        bot(id)?.name ?? "the bot"
    }
}
