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
    private struct PendingBotEdit {
        let id: UUID
        let patch: BotPatch
    }

    /// Each bot's panel, made when first asked for. Views observe a panel
    /// itself, so making one while drawing changes nothing they read.
    @ObservationIgnored private var panels: [String: BotPanel] = [:]
    /// Server-confirmed snapshots for bots with in-flight optimistic edits.
    @ObservationIgnored private var committedBots: [String: Bot] = [:]
    /// Ordered in-flight optimistic patches per bot.
    @ObservationIgnored private var pendingEdits: [String: [PendingBotEdit]] = [:]
    /// Tail task per bot so rapid consecutive edits reach the server in order.
    @ObservationIgnored private var pendingUpdateTasks: [String: Task<Bool, Never>] = [:]
    /// Monotonic counter bumped on optimistic starts and completions so stale
    /// background polls cannot overwrite fresher local or committed edits.
    @ObservationIgnored private var mutationGeneration = 0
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
        let startedGeneration = mutationGeneration
        // Polling repeats the same answer; assigning it anyway would redraw
        // every view that reads the list.
        do {
            let loaded = try await repository.listBots()
            if startedGeneration == mutationGeneration {
                let merged = applyingPendingEdits(to: loaded)
                if merged != bots {
                    bots = merged
                }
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

    @discardableResult
    func update(_ id: String, _ patch: BotPatch) async -> Bool {
        await startUpdate(id, patch).value
    }

    /// Applies `patch` to local bot state synchronously so avatars, names,
    /// settings, and group memberships react in the same frame, then sends the
    /// update in per-bot order and rolls back cleanly with a toast on failure.
    @discardableResult
    func startUpdate(_ id: String, _ patch: BotPatch) -> Task<Bool, Never> {
        guard connection.canWriteWorkspace else {
            toasts.show(ConnectionStore.viewerReadOnlyMessage, style: .danger)
            return Task { false }
        }
        guard let repository = connection.repository else {
            return Task { false }
        }
        let token = UUID()
        let previousName = name(of: id)
        mutationGeneration += 1
        if let index = bots.firstIndex(where: { $0.id == id }) {
            if committedBots[id] == nil {
                committedBots[id] = bots[index]
            }
            pendingEdits[id, default: []].append(PendingBotEdit(id: token, patch: patch))
            bots[index] = effectiveBot(for: id, fallback: bots[index])
        }
        let previousTask = pendingUpdateTasks[id]
        let task = Task<Bool, Never> {
            _ = await previousTask?.value
            guard !Task.isCancelled else { return false }
            do {
                let updated = try await repository.updateBot(id: id, patch: patch)
                guard !Task.isCancelled else { return false }
                self.finishUpdate(id: id, token: token, result: .success(updated), previousName: previousName)
                return true
            } catch {
                guard !Task.isCancelled else { return false }
                self.finishUpdate(id: id, token: token, result: .failure(error), previousName: previousName)
                return false
            }
        }
        pendingUpdateTasks[id] = task
        return task
    }

    @discardableResult
    func rename(_ id: String, to name: String) async -> Bool {
        await startRename(id, to: name).value
    }

    @discardableResult
    func startRename(_ id: String, to name: String) -> Task<Bool, Never> {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty, trimmed != bot(id)?.name else {
            return Task { true }
        }
        return startUpdate(id, BotPatch(name: trimmed))
    }

    func setPinned(_ id: String, pinned: Bool) async {
        guard connection.canWriteWorkspace else {
            toasts.show(ConnectionStore.viewerReadOnlyMessage, style: .danger)
            return
        }
        let previousPins = Dictionary(uniqueKeysWithValues: bots.map { ($0.id, $0.pinned) })
        let ids = BotDirectory.pinOrder(bots, setting: id, pinned: pinned)
        mutationGeneration += 1
        for index in bots.indices {
            bots[index].pinned = ids.firstIndex(of: bots[index].id).map { $0 + 1 }
        }
        if await request("Couldn't update pins", { try await $0.setBotPins(ids: ids) }) == nil {
            mutationGeneration += 1
            for index in bots.indices {
                bots[index].pinned = previousPins[bots[index].id] ?? nil
            }
        }
    }

    func delete(_ id: String) async -> Bool {
        guard await request("Couldn't delete \(name(of: id))", { try await $0.deleteBot(id: id) }) != nil else {
            return false
        }
        mutationGeneration += 1
        bots.removeAll { $0.id == id }
        // The backend drops a deleted bot from every group it was in.
        for index in bots.indices where bots[index].members?.contains(id) == true {
            bots[index].members?.removeAll { $0 == id }
        }
        committedBots[id] = nil
        pendingEdits[id] = nil
        pendingUpdateTasks[id]?.cancel()
        pendingUpdateTasks[id] = nil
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
        committedBots = [:]
        pendingEdits = [:]
        for task in pendingUpdateTasks.values {
            task.cancel()
        }
        pendingUpdateTasks = [:]
        mutationGeneration += 1
    }

    private func finishUpdate(
        id: String,
        token: UUID,
        result: Result<Bot, any Error>,
        previousName: String
    ) {
        if var edits = pendingEdits[id] {
            edits.removeAll { $0.id == token }
            pendingEdits[id] = edits.isEmpty ? nil : edits
        }
        mutationGeneration += 1
        switch result {
        case let .success(updated):
            if pendingEdits[id] == nil {
                committedBots[id] = nil
                pendingUpdateTasks[id] = nil
                if let index = bots.firstIndex(where: { $0.id == updated.id }) {
                    bots[index] = updated
                }
            } else {
                committedBots[id] = updated
                if let index = bots.firstIndex(where: { $0.id == updated.id }) {
                    bots[index] = effectiveBot(for: id, fallback: updated)
                }
            }
        case let .failure(error):
            toasts.show("Couldn't update \(previousName): \(error.localizedDescription)", style: .danger)
            if let index = bots.firstIndex(where: { $0.id == id }) {
                if let baseline = committedBots[id] {
                    bots[index] = effectiveBot(for: id, fallback: baseline)
                }
            }
            if pendingEdits[id] == nil {
                committedBots[id] = nil
                pendingUpdateTasks[id] = nil
            }
        }
    }

    private func effectiveBot(for id: String, fallback: Bot) -> Bot {
        let baseline = committedBots[id] ?? fallback
        return (pendingEdits[id] ?? []).reduce(baseline) { current, edit in
            current.applying(edit.patch)
        }
    }

    private func applyingPendingEdits(to loaded: [Bot]) -> [Bot] {
        guard !pendingEdits.isEmpty else { return loaded }
        return loaded.map { bot in
            guard let edits = pendingEdits[bot.id], !edits.isEmpty else {
                return bot
            }
            return edits.reduce(bot) { current, edit in
                current.applying(edit.patch)
            }
        }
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
