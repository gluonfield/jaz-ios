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
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var routines: [String: [BotRoutine]] = [:]
    private(set) var loadedRoutines: Set<String> = []
    private(set) var pendingPosts: [String: [PendingGroupPost]] = [:]
    /// A bot just created here, whose chat opens on its details to name it.
    private var freshBotID: String?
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
        isLoading = true
        defer {
            refreshInFlight = false
            isLoading = false
        }
        do {
            bots = try await repository.listBots()
            error = nil
            hasLoaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Keeps faces and unread marks current: quickly while a bot works.
    func pollUntilCancelled() async {
        while !Task.isCancelled {
            let delay = bots.contains(where: \.isWorking) ? 3.0 : 15.0
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            await refresh()
        }
    }

    /// An open chat polls every 2s, as the desktop's group chat does, so who
    /// is working stays current.
    func pollOpenChatUntilCancelled() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            await refresh()
        }
    }

    func createBot() async -> Bot? {
        guard let repository = connection.repository else { return nil }
        do {
            let bot = try await repository.createBot(CreateBotRequest(name: "New bot", avatar: .random()))
            bots.insert(bot, at: 0)
            freshBotID = bot.id
            return bot
        } catch {
            toasts.show("Couldn't create a bot: \(error.localizedDescription)", style: .danger)
            return nil
        }
    }

    func createGroup(name: String, members: [String]) async -> Bot? {
        guard let repository = connection.repository else { return nil }
        do {
            let group = try await repository.createBotGroup(CreateBotGroupRequest(name: name, members: members))
            bots.insert(group, at: 0)
            return group
        } catch {
            toasts.show("Couldn't create the group: \(error.localizedDescription)", style: .danger)
            return nil
        }
    }

    @discardableResult
    func update(_ id: String, _ patch: BotPatch) async -> Bool {
        guard let repository = connection.repository else { return false }
        do {
            let updated = try await repository.updateBot(id: id, patch: patch)
            replace(updated)
            return true
        } catch {
            let name = bot(id)?.name ?? "the bot"
            toasts.show("Couldn't update \(name): \(error.localizedDescription)", style: .danger)
            return false
        }
    }

    func rename(_ id: String, to name: String) async {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty, trimmed != bot(id)?.name else { return }
        await update(id, BotPatch(name: trimmed))
    }

    func setPinned(_ id: String, pinned: Bool) async {
        guard let repository = connection.repository else { return }
        let ids = BotDirectory.pinOrder(bots, setting: id, pinned: pinned)
        applyPins(ids)
        do {
            try await repository.setBotPins(ids: ids)
        } catch {
            toasts.show("Couldn't update pins: \(error.localizedDescription)", style: .danger)
            await refresh()
        }
    }

    func delete(_ id: String) async -> Bool {
        guard let repository = connection.repository else { return false }
        do {
            try await repository.deleteBot(id: id)
            bots.removeAll { $0.id == id }
            // The backend drops a deleted bot from every group it was in.
            for index in bots.indices where bots[index].members?.contains(id) == true {
                bots[index].members?.removeAll { $0 == id }
            }
            routines[id] = nil
            loadedRoutines.remove(id)
            return true
        } catch {
            let name = bot(id)?.name ?? "the bot"
            toasts.show("Couldn't delete \(name): \(error.localizedDescription)", style: .danger)
            return false
        }
    }

    /// Whether the chat opening for this bot should first ask for its name.
    func takeFresh(_ id: String) -> Bool {
        guard freshBotID == id else { return false }
        freshBotID = nil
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
        guard let repository = connection.repository else { return }
        let post = PendingGroupPost(text: text, attachments: attachments)
        pendingPosts[groupID, default: []].append(post)
        defer {
            pendingPosts[groupID]?.removeAll { $0.id == post.id }
        }
        do {
            var attachmentIDs: [String] = []
            for attachment in attachments {
                let uploaded = try await repository.uploadAttachment(sessionID: groupID, attachment: attachment)
                TranscriptImageStore.shared.seedUpload(attachment, as: uploaded.id, sessionID: groupID)
                attachmentIDs.append(uploaded.id)
            }
            try await repository.postGroupMessage(
                groupID: groupID,
                request: GroupMessageRequest(text: text, attachmentIDs: attachmentIDs)
            )
            await sessions.loadThread(id: groupID, force: true)
        } catch {
            toasts.show("Couldn't send: \(error.localizedDescription)", style: .danger)
        }
    }

    // MARK: Routines

    func loadRoutines(botID: String) async {
        guard let repository = connection.repository else { return }
        do {
            routines[botID] = try await repository.botRoutines(botID: botID)
            loadedRoutines.insert(botID)
        } catch {
            toasts.show("Couldn't load routines: \(error.localizedDescription)", style: .danger)
        }
    }

    func toggleRoutine(_ routine: BotRoutine, botID: String) async {
        guard let repository = connection.repository else { return }
        do {
            let updated = try await repository.setRoutineStatus(
                id: routine.id,
                status: routine.isPaused ? "active" : "paused"
            )
            if let index = routines[botID]?.firstIndex(where: { $0.id == routine.id }) {
                routines[botID]?[index] = updated
            }
        } catch {
            toasts.show("Couldn't update \(routine.name): \(error.localizedDescription)", style: .danger)
        }
    }

    func runRoutine(_ routine: BotRoutine, botID: String) async {
        guard let repository = connection.repository else { return }
        do {
            try await repository.runRoutine(id: routine.id)
            await loadRoutines(botID: botID)
            await refresh()
        } catch {
            toasts.show("Couldn't run \(routine.name): \(error.localizedDescription)", style: .danger)
        }
    }

    func deleteRoutine(_ routine: BotRoutine, botID: String) async {
        guard let repository = connection.repository else { return }
        do {
            try await repository.deleteRoutine(id: routine.id)
            routines[botID]?.removeAll { $0.id == routine.id }
        } catch {
            toasts.show("Couldn't delete \(routine.name): \(error.localizedDescription)", style: .danger)
        }
    }

    func reset() {
        bots = []
        hasLoaded = false
        isLoading = false
        error = nil
        routines = [:]
        loadedRoutines = []
        pendingPosts = [:]
        freshBotID = nil
    }

    private func replace(_ updated: Bot) {
        if let index = bots.firstIndex(where: { $0.id == updated.id }) {
            bots[index] = updated
        } else {
            bots.insert(updated, at: 0)
        }
    }

    private func applyPins(_ ids: [String]) {
        for index in bots.indices {
            bots[index].pinned = ids.firstIndex(of: bots[index].id).map { $0 + 1 }
        }
    }
}
