import Foundation
import Observation

@MainActor
@Observable
final class BotStore {
    private let connection: ConnectionStore
    private let sessions: SessionStore
    private let toasts: ToastStore
    private let cache: (any ThreadCache)?

    private(set) var bots: [Bot] = []
    @ObservationIgnored var onBotRefresh: (([Bot], [Bot]) -> Void)?
    private(set) var hasLoaded = false
    private(set) var error: String?
    private(set) var pendingPosts: [String: [PendingGroupPost]] = [:]
    /// The threads each bot started, as last loaded. A chat's events say
    /// when a thread starts or stops, but its page of them can be too short
    /// to reach back to a thread that has run a long while.
    private(set) var sideChats: [String: [JazSession]] = [:]
    private struct BotEditQueue {
        struct PendingEdit {
            let id: UUID
            let patch: BotPatch
        }

        var committed: Bot
        var pending: [PendingEdit] = []
        var tasks: [UUID: Task<Bool, Never>] = [:]
        var tailTask: Task<Bool, Never>?

        func effectiveBot(from baseline: Bot? = nil) -> Bot {
            pending.reduce(baseline ?? committed) { current, edit in
                current.applying(edit.patch)
            }
        }

        mutating func cancelAll() {
            for task in tasks.values {
                task.cancel()
            }
            tasks.removeAll()
            pending.removeAll()
            tailTask = nil
        }
    }

    /// Each bot's panel, made when first asked for. Views observe a panel
    /// itself, so making one while drawing changes nothing they read.
    @ObservationIgnored private var panels: [String: BotPanel] = [:]
    /// Per-bot optimistic edit queues: committed baseline, pending patches,
    /// and all in-flight serialized tasks so delete/reset can cancel every one.
    @ObservationIgnored private var editQueues: [String: BotEditQueue] = [:]
    /// Monotonic counter used to reject stale background `refresh()` results.
    @ObservationIgnored private var mutationGeneration = 0
    /// Generation of the last list-wide mutation (create, delete, pin, reset).
    @ObservationIgnored private var listMutationGeneration = 0
    /// Generation of the last per-bot optimistic start/commit/rollback.
    @ObservationIgnored private var botMutationGeneration: [String: Int] = [:]
    /// Generation of the latest `setPinned` call so a failing older request
    /// never overwrites a newer pin order.
    @ObservationIgnored private var pinGeneration = 0
    private var refreshInFlight = false

    init(
        connection: ConnectionStore,
        sessions: SessionStore,
        toasts: ToastStore,
        cache: (any ThreadCache)? = nil
    ) {
        self.connection = connection
        self.sessions = sessions
        self.toasts = toasts
        self.cache = cache
        if let cached = cache?.bots(), !cached.isEmpty {
            bots = cached
        }
    }

    func reloadForActiveScope() {
        let cached = cache?.bots() ?? []
        bots = cached
        hasLoaded = false
        error = nil
        pendingPosts = [:]
        sideChats = [:]
        panels = [:]
        for key in Array(editQueues.keys) {
            editQueues[key]?.cancelAll()
        }
        editQueues = [:]
        botMutationGeneration = [:]
        pinGeneration += 1
        bumpListGeneration()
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
        let startedListGeneration = listMutationGeneration
        // Polling repeats the same answer; assigning it anyway would redraw
        // every view that reads the list.
        do {
            let loaded = try await repository.listBots()
            guard !Task.isCancelled, connection.repository === repository else { return }
            if startedListGeneration == listMutationGeneration {
                let merged = mergeLoadedBots(loaded, startedGeneration: startedGeneration)
                if merged != bots {
                    onBotRefresh?(bots, merged)
                    bots = merged
                    cache?.setBots(merged)
                }
                connection.rememberPrimaryVoiceBot(BotDirectory.primary(in: merged).map(VoiceBot.init), from: repository)
                connection.rememberShortcutBots(merged, from: repository)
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
        bumpListGeneration()
        bots.insert(bot, at: 0)
        cache?.setBots(bots)
        return bot
    }

    func createGroup(name: String, members: [String]) async -> Bot? {
        guard let group = await request("Couldn't create the group", {
            try await $0.createBotGroup(CreateBotGroupRequest(name: name, members: members))
        }) else { return nil }
        bumpListGeneration()
        bots.insert(group, at: 0)
        cache?.setBots(bots)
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
        bumpBotGeneration(id)
        let previousTask = editQueues[id]?.tailTask
        if let index = bots.firstIndex(where: { $0.id == id }) {
            var queue = editQueues[id] ?? BotEditQueue(committed: bots[index])
            queue.pending.append(.init(id: token, patch: patch))
            bots[index] = queue.effectiveBot()
            editQueues[id] = queue
        }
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
        if var queue = editQueues[id] {
            queue.tasks[token] = task
            queue.tailTask = task
            editQueues[id] = queue
        }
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
        guard connection.repository != nil else { return }
        let previousPins = Dictionary(uniqueKeysWithValues: bots.map { ($0.id, $0.pinned) })
        let ids = BotDirectory.pinOrder(bots, setting: id, pinned: pinned)
        pinGeneration += 1
        let currentPinGeneration = pinGeneration
        bumpListGeneration()
        for index in bots.indices {
            bots[index].pinned = ids.firstIndex(of: bots[index].id).map { $0 + 1 }
        }
        if await request("Couldn't update pins", { try await $0.setBotPins(ids: ids) }) == nil {
            guard pinGeneration == currentPinGeneration else { return }
            bumpListGeneration()
            for index in bots.indices {
                bots[index].pinned = previousPins[bots[index].id] ?? nil
            }
        }
        cache?.setBots(bots)
    }

    func delete(_ id: String) async -> Bool {
        guard await request("Couldn't delete \(name(of: id))", { try await $0.deleteBot(id: id) }) != nil else {
            return false
        }
        bumpListGeneration()
        bots.removeAll { $0.id == id }
        // The backend drops a deleted bot from every group it was in.
        for index in bots.indices where bots[index].members?.contains(id) == true {
            bots[index].members?.removeAll { $0 == id }
        }
        cache?.setBots(bots)
        cache?.removeDetail(for: id)
        if var queue = editQueues.removeValue(forKey: id) {
            queue.cancelAll()
        }
        botMutationGeneration[id] = nil
        panels[id] = nil
        sideChats[id] = nil
        return true
    }

    func markSeen(_ id: String) async {
        guard let index = bots.firstIndex(where: { $0.id == id }), bots[index].unread else { return }
        bots[index].unread = false
        cache?.setBots(bots)
        guard connection.canWriteWorkspace, let repository = connection.repository else { return }
        _ = try? await repository.markThreadSeen(id: id)
    }

    /// Posts to a group: uploads the files to the group thread, then hands
    /// the post to the room, which routes it to the members it mentions.
    func postToGroup(_ groupID: String, text: String, attachments: [AttachmentUpload], reply: MessageReply? = nil) async {
        guard connection.canWriteWorkspace else {
            toasts.show(ConnectionStore.viewerReadOnlyMessage, style: .danger)
            return
        }
        let post = PendingGroupPost(
            text: groupPostText(text, replyingTo: reply),
            attachments: attachments,
            sentAt: .now,
            afterSeq: sessions.details[groupID]?.replayCursor ?? 0
        )
        // Photos show from the phone while they upload.
        for attachment in attachments {
            TranscriptImageStore.shared.seedUpload(attachment, as: attachment.id, sessionID: groupID)
        }
        pendingPosts[groupID, default: []].append(post)
        await deliver(post.id, to: groupID)
    }

    private func groupPostText(_ text: String, replyingTo reply: MessageReply?) -> String {
        guard let reply else { return text }
        // Group posts carry text and attachments. Escape quoted mentions and
        // bot links so routing uses only mentions in the new message.
        let excerpt = MentionCodec.plainText(reply.text)
            .replacingOccurrences(of: "@", with: "&#64;")
            .replacingOccurrences(of: "[", with: "&#91;")
        let quote = excerpt.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { "> \($0)" }
            .joined(separator: "\n")
        return "\(quote)\n\n\(text)".trimmed
    }

    /// Posts again a post the room never took. It goes to the end of the
    /// chat, as a post made now would.
    func retryPost(_ id: UUID, in groupID: String) async {
        guard connection.canWriteWorkspace,
              let index = pendingPosts[groupID]?.firstIndex(where: { $0.id == id }),
              var post = pendingPosts[groupID]?[index],
              case .failed = post.delivery
        else { return }
        post.delivery = .sending
        post.sentAt = .now
        pendingPosts[groupID]?.remove(at: index)
        pendingPosts[groupID]?.append(post)
        await deliver(id, to: groupID)
    }

    /// Deletes a post the room never took.
    func discardPost(_ id: UUID, in groupID: String) {
        guard case .failed = pendingPosts[groupID]?.first(where: { $0.id == id })?.delivery else { return }
        pendingPosts[groupID]?.removeAll { $0.id == id }
    }

    /// Takes a post to its room. The post stays in the chat throughout: not
    /// sent if the room never takes it, and otherwise until the chat has
    /// loaded the room's copy of it.
    private func deliver(_ id: UUID, to groupID: String) async {
        guard let post = pendingPosts[groupID]?.first(where: { $0.id == id }) else { return }
        do {
            guard let repository = connection.repository else { throw APIError.missingRepository }
            let uploaded: [Attachment]
            if let arrived = post.uploaded {
                uploaded = arrived
            } else {
                uploaded = try await sessions.uploads.uploaded(post.attachments, sessionID: groupID)
                updatePost(id, in: groupID) { $0.uploaded = uploaded }
            }
            try await repository.postGroupMessage(
                groupID: groupID,
                request: GroupMessageRequest(text: post.text, attachmentIDs: uploaded.map(\.id))
            )
        } catch {
            updatePost(id, in: groupID) { $0.delivery = .failed(error.localizedDescription) }
            return
        }
        updatePost(id, in: groupID) { $0.delivery = .accepted }
        // The post goes once its rise from the composer is over, so its entry
        // keeps one identity all the way in; meanwhile its copy, from the
        // event stream or the reload, takes the entry over.
        try? await Task.sleep(for: SentMessageMotion.remaining(since: post.sentAt))
        // The room recorded the post before it answered, so any load from
        // here on holds its copy. Until one succeeds the post stays.
        var wait = Duration.seconds(1)
        while pendingPosts[groupID]?.contains(where: { $0.id == id }) == true {
            if await sessions.loadThread(id: groupID, force: true) {
                pendingPosts[groupID]?.removeAll { $0.id == id }
                return
            }
            try? await Task.sleep(for: wait)
            wait = min(wait * 2, .seconds(15))
        }
    }

    private func updatePost(_ id: UUID, in groupID: String, _ change: (inout PendingGroupPost) -> Void) {
        guard var posts = pendingPosts[groupID], let index = posts.firstIndex(where: { $0.id == id }) else { return }
        change(&posts[index])
        pendingPosts[groupID] = posts
    }

    func reset() {
        bots = []
        hasLoaded = false
        error = nil
        pendingPosts = [:]
        sideChats = [:]
        panels = [:]
        for key in Array(editQueues.keys) {
            editQueues[key]?.cancelAll()
        }
        editQueues = [:]
        botMutationGeneration = [:]
        pinGeneration += 1
        bumpListGeneration()
    }

    private func bumpListGeneration() {
        mutationGeneration += 1
        listMutationGeneration = mutationGeneration
    }

    private func bumpBotGeneration(_ id: String) {
        mutationGeneration += 1
        botMutationGeneration[id] = mutationGeneration
    }

    private func finishUpdate(
        id: String,
        token: UUID,
        result: Result<Bot, any Error>,
        previousName: String
    ) {
        guard var queue = editQueues[id] else {
            if case let .success(updated) = result,
               let index = bots.firstIndex(where: { $0.id == updated.id })
            {
                bumpBotGeneration(id)
                bots[index] = updated
                cache?.setBots(bots)
            } else if case let .failure(error) = result {
                toasts.show("Couldn't update \(previousName): \(error.localizedDescription)", style: .danger)
            }
            return
        }
        queue.pending.removeAll { $0.id == token }
        queue.tasks[token] = nil
        bumpBotGeneration(id)
        switch result {
        case let .success(updated):
            queue.committed = updated
            let resolved = queue.effectiveBot()
            if let index = bots.firstIndex(where: { $0.id == updated.id }) {
                bots[index] = resolved
                cache?.setBots(bots)
            }
        case let .failure(error):
            toasts.show("Couldn't update \(previousName): \(error.localizedDescription)", style: .danger)
            let resolved = queue.effectiveBot()
            if let index = bots.firstIndex(where: { $0.id == id }) {
                bots[index] = resolved
                cache?.setBots(bots)
            }
        }
        if queue.pending.isEmpty {
            editQueues[id] = nil
        } else {
            editQueues[id] = queue
        }
    }

    private func mergeLoadedBots(_ loaded: [Bot], startedGeneration: Int) -> [Bot] {
        let localByID = Dictionary(uniqueKeysWithValues: bots.map { ($0.id, $0) })
        return loaded.map { serverBot in
            let lastBotGeneration = botMutationGeneration[serverBot.id] ?? 0
            if startedGeneration < lastBotGeneration, let local = localByID[serverBot.id] {
                return local
            }
            if var queue = editQueues[serverBot.id], !queue.pending.isEmpty {
                queue.committed = serverBot
                editQueues[serverBot.id] = queue
                return queue.effectiveBot()
            }
            return serverBot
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
