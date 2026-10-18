import Foundation
import Observation

/// A group post on its way, shown in the chat until the group thread has it.
struct PendingGroupPost: Identifiable, Hashable {
    var id = UUID()
    var text: String
    var attachments: [AttachmentUpload]
}

@MainActor
@Observable
final class BotStore {
    private let connection: ConnectionStore
    private let sessions: SessionStore
    private let toasts: ToastStore

    private(set) var bots: [Bot] = []
    private(set) var hasLoaded = false
    private(set) var error: String?
    /// Each bot's routines once loaded; a missing entry is still loading.
    private(set) var routines: [String: [BotRoutine]] = [:]
    private(set) var pendingPosts: [String: [PendingGroupPost]] = [:]
    /// Each bot's activity, newest first, once loaded.
    private(set) var activity: [String: [BotActivityItem]] = [:]
    /// Each routine's recent runs, by routine, once loaded.
    private(set) var runs: [String: [RoutineRun]] = [:]
    /// Each bot's identity files once loaded.
    private(set) var files: [String: [BotFileName: BotFile]] = [:]
    /// Edits to bots' files not saved yet, by bot and file; they outlast the
    /// editor, so leaving it loses nothing.
    private var drafts: [String: BotFileDraft] = [:]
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

    func bot(_ id: String) -> Bot? {
        bots.first { $0.id == id }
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

    /// Keeps faces and unread marks current: quickly while a bot works.
    func pollUntilCancelled() async {
        await poll(every: { self.bots.contains(where: \.isWorking) ? 3 : 15 }, refresh)
    }

    /// An open chat polls every 2s, as the desktop's group chat does, so who
    /// is working stays current.
    func pollOpenChatUntilCancelled() async {
        await poll(every: { 2 }, refresh)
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
        routines[id] = nil
        activity[id] = nil
        files[id] = nil
        drafts = drafts.filter { !$0.key.hasPrefix("\(id)/") }
        return true
    }

    func markSeen(_ id: String) async {
        guard let index = bots.firstIndex(where: { $0.id == id }), bots[index].unread,
              let repository = connection.repository
        else { return }
        bots[index].unread = false
        _ = try? await repository.markThreadSeen(id: id)
    }

    /// Posts to a group: uploads the files to the group thread, then hands
    /// the post to the room, which routes it to the members it mentions.
    func postToGroup(_ groupID: String, text: String, attachments: [AttachmentUpload]) async {
        let post = PendingGroupPost(text: text, attachments: attachments)
        pendingPosts[groupID, default: []].append(post)
        defer {
            pendingPosts[groupID]?.removeAll { $0.id == post.id }
        }
        guard await request("Couldn't send", { repository in
            let uploaded = try await repository.uploadAttachments(attachments, sessionID: groupID)
            try await repository.postGroupMessage(
                groupID: groupID,
                request: GroupMessageRequest(text: text, attachmentIDs: uploaded.map(\.id))
            )
        }) != nil else { return }
        await sessions.loadThread(id: groupID, force: true)
    }

    // MARK: The bot panel

    /// Keeps a bot's panel current, as the desktop does: its activity,
    /// routines and files every 3s while anything runs, otherwise every 15s.
    func pollPanelUntilCancelled(botID: String) async {
        await loadPanel(botID: botID)
        await poll(every: { self.panelIsBusy(botID) ? 3 : 15 }) {
            await self.loadPanel(botID: botID)
        }
    }

    /// Keeps a routine's recent runs current: every 2s while one is queued or
    /// running, as the desktop's routine details.
    func pollRunsUntilCancelled(routineID: String) async {
        let load = { await self.refresh(\.runs, key: routineID) { try await $0.routineRuns(id: routineID) } }
        await load()
        await poll(every: { self.runs[routineID]?.contains { $0.status.isActive } == true ? 2 : 15 }, load)
    }

    func refreshFiles(botID: String) async {
        await refresh(\.files, key: botID) { repository in
            Dictionary(try await repository.botFiles(botID: botID).map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
        }
    }

    func toggleRoutine(_ routine: BotRoutine, botID: String) async {
        let status = routine.isPaused ? "active" : "paused"
        guard await request("Couldn't update \(routine.name)", {
            try await $0.setRoutineStatus(id: routine.id, status: status)
        }) != nil else { return }
        await afterRoutineAction(botID: botID)
    }

    func runRoutine(_ routine: BotRoutine, botID: String) async {
        guard await request("Couldn't run \(routine.name)", { try await $0.runRoutine(id: routine.id) }) != nil else { return }
        await afterRoutineAction(botID: botID)
    }

    func deleteRoutine(_ routine: BotRoutine, botID: String) async {
        guard await request("Couldn't delete \(routine.name)", { try await $0.deleteRoutine(id: routine.id) }) != nil else { return }
        await afterRoutineAction(botID: botID)
    }

    /// The person's draft of a bot's file: an unsaved edit left earlier, or
    /// the file as it now is.
    func draft(botID: String, name: BotFileName) async -> BotFileDraft? {
        let key = "\(botID)/\(name.rawValue)"
        if let draft = drafts[key], draft.isPending {
            return draft
        }
        await refreshFiles(botID: botID)
        guard let file = files[botID]?[name] else { return nil }
        let draft = BotFileDraft(file: file, botID: botID, store: self)
        drafts[key] = draft
        return draft
    }

    enum FileSave {
        case saved(BotFile)
        /// The bot changed the file since it was read.
        case conflict
        case failed(String)
    }

    /// Saves the person's edit over the version they read, so the bot's own
    /// writes meanwhile are never overwritten unseen.
    func saveFile(botID: String, name: BotFileName, content: String, version: String) async -> FileSave {
        guard let repository = connection.repository else {
            return .failed(APIError.missingRepository.localizedDescription)
        }
        do {
            let saved = try await repository.saveBotFile(botID: botID, name: name, content: content, version: version)
            files[botID]?[name] = saved
            return .saved(saved)
        } catch let APIError.http(status, _) where status == 409 {
            return .conflict
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func loadPanel(botID: String) async {
        async let activity: Void = refresh(\.activity, key: botID) { try await $0.botActivity(botID: botID) }
        async let routines: Void = refresh(\.routines, key: botID) { try await $0.botRoutines(botID: botID) }
        async let files: Void = refreshFiles(botID: botID)
        _ = await (activity, routines, files)
    }

    private func panelIsBusy(_ botID: String) -> Bool {
        activity[botID]?.contains(where: \.isRunning) == true ||
            routines[botID]?.contains { $0.lastRunStatus?.isActive == true } == true
    }

    /// A routine changed: its list and the bots' faces follow.
    private func afterRoutineAction(botID: String) async {
        async let routines: Void = refresh(\.routines, key: botID) { try await $0.botRoutines(botID: botID) }
        async let list: Void = refresh()
        _ = await (routines, list)
    }

    func reset() {
        bots = []
        hasLoaded = false
        error = nil
        routines = [:]
        pendingPosts = [:]
        activity = [:]
        runs = [:]
        files = [:]
        drafts = [:]
    }

    /// Runs one request against the backend; a failure shows as a toast and
    /// returns nil.
    private func request<T>(_ failure: String, _ body: (any SessionRepository) async throws -> T) async -> T? {
        guard let repository = connection.repository else { return nil }
        do {
            return try await body(repository)
        } catch {
            toasts.show("\(failure): \(error.localizedDescription)", style: .danger)
            return nil
        }
    }

    /// Loads one thing quietly: a failed load keeps what was shown, and an
    /// unchanged answer is not assigned, so views reading it do not redraw.
    private func refresh<Value: Equatable>(
        _ field: ReferenceWritableKeyPath<BotStore, [String: Value]>,
        key: String,
        _ load: (any SessionRepository) async throws -> Value
    ) async {
        guard let repository = connection.repository,
              let loaded = try? await load(repository),
              self[keyPath: field][key] != loaded
        else { return }
        self[keyPath: field][key] = loaded
    }

    /// Waits as long as `interval` says, then works, until cancelled.
    private func poll(every interval: () -> Double, _ work: () async -> Void) async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(interval()))
            } catch {
                return
            }
            await work()
        }
    }

    private func name(of id: String) -> String {
        bot(id)?.name ?? "the bot"
    }
}
