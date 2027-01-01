import Foundation
import Observation

/// One bot's panel: what it does, its routines and their runs, and its
/// instructions and memory. It is kept between openings, as are edits to
/// the files not saved yet, so leaving the editor loses nothing.
@MainActor
@Observable
final class BotPanel {
    enum Tab: String, CaseIterable {
        case tasks = "Tasks"
        case artifacts = "Artifacts"
        case routines = "Routines"
        case identity = "Identity"
    }

    /// A tab has at most one current request. Keep a failed request so
    /// retry uses the same history window or cursor.
    struct Load {
        let id = UUID()
        let older: Bool
        var error: String?

        var loadingOlder: Bool { older && error == nil }
    }

    let botID: String
    private(set) var threads: BotThreadPage?
    private(set) var artifacts: BotArtifactFeed?
    private(set) var routines: [BotRoutine]?
    private(set) var files: [BotFileName: BotFile]?
    private(set) var runs: [String: [RoutineRun]] = [:]
    private(set) var loads: [Tab: Load] = [:]

    private static let historyStep = 50
    @ObservationIgnored private var threadLimit = BotPanel.historyStep
    private var drafts: [BotFileName: BotFileDraft] = [:]
    /// Moves on after every action, so a load that set out before it cannot
    /// put back what the action changed.
    @ObservationIgnored private var generation = 0
    private let connection: ConnectionStore
    private let toasts: ToastStore
    /// A routine changed, which the bot list shows as the bot's mood.
    private let routineChanged: () async -> Void

    init(botID: String, connection: ConnectionStore, toasts: ToastStore, routineChanged: @escaping () async -> Void) {
        self.botID = botID
        self.connection = connection
        self.toasts = toasts
        self.routineChanged = routineChanged
    }

    func isBusy(_ tab: Tab) -> Bool {
        switch tab {
        case .tasks: threads?.threads.contains { $0.section == .working } == true
        case .routines: routines?.contains { $0.lastRunStatus?.isActive == true } == true
        case .artifacts, .identity: false
        }
    }

    func routine(_ id: String) -> BotRoutine? {
        routines?.first { $0.id == id }
    }

    /// A run of the routine is queued or running.
    func isRunning(_ routineID: String) -> Bool {
        routine(routineID)?.lastRunStatus?.isActive == true ||
            runs[routineID]?.contains { $0.status.isActive } == true
    }

    // MARK: Loading

    /// Only visible lists poll. Older thread requests widen the history
    /// window, while artifacts use an opaque cursor and append in place.
    func keepLoaded(_ tab: Tab) async {
        await load(tab)
        guard tab == .tasks || tab == .routines else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(isBusy(tab) ? 3 : 15))
            } catch {
                return
            }
            // Polls never overtake an explicit load. A transient refresh
            // failure can recover on the next tick.
            if let load = loads[tab], load.error == nil || load.older { continue }
            await load(tab)
        }
    }

    func load(_ tab: Tab, older: Bool = false) async {
        // An answer can arrive mid-pagination. Fetch the wider window
        // again so the pre-answer response cannot restore the question.
        let request = Load(older: older || loads[tab]?.loadingOlder == true)
        loads[tab] = request
        let started = generation
        func current() -> Bool {
            !Task.isCancelled && loads[tab]?.id == request.id && (tab != .routines || started == generation)
        }
        defer {
            if loads[tab]?.id == request.id, loads[tab]?.error == nil { loads[tab] = nil }
        }
        do {
            guard let repo = connection.repository else { throw APIError.missingRepository }
            switch tab {
            case .tasks:
                let limit = threadLimit + (request.older ? Self.historyStep : 0)
                let page = try await repo.botThreads(botID: botID, limit: limit)
                guard current() else { return }
                threadLimit = limit
                if threads != page { threads = page }
            case .artifacts:
                let cursor = request.older ? artifacts?.next : nil
                let page = try await repo.botArtifacts(botID: botID, before: cursor)
                guard current() else { return }
                if cursor == nil {
                    artifacts = BotArtifactFeed(page)
                } else {
                    artifacts?.append(page)
                }
            case .routines:
                let loaded = try await repo.botRoutines(botID: botID)
                guard current() else { return }
                if routines != loaded { routines = loaded }
            case .identity:
                let loaded = try await readFiles()
                guard current() else { return }
                files = loaded
            }
        } catch {
            guard current() else { return }
            loads[tab]?.error = error.localizedDescription
        }
    }

    /// Loads a routine's runs, and keeps them current every 2s while one is
    /// queued or running, as the desktop's routine details.
    func keepRunsLoaded(_ routineID: String) async {
        guard isRunning(routineID) else {
            await loadRuns(routineID)
            return
        }
        await repeatUntilCancelled(every: 2) {
            await loadRuns(routineID)
        }
    }

    private func loadRuns(_ routineID: String) async {
        let started = generation
        guard case let .success(loaded) = await attempt({ try await $0.routineRuns(id: routineID) }),
              started == generation,
              runs[routineID] != loaded
        else { return }
        runs[routineID] = loaded
    }

    private func readFiles() async throws -> [BotFileName: BotFile] {
        let loaded = try await attempt { try await $0.botFiles.list(botID: self.botID) }.get()
        return Dictionary(loaded.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
    }

    func draftState(_ name: BotFileName) -> BotFileDraft.State? {
        drafts[name]?.state
    }

    func draftStatusLabel(_ name: BotFileName) -> String? {
        drafts[name]?.statusLabel
    }

    // MARK: Routines

    func toggle(_ routine: BotRoutine) async {
        guard connection.canWriteWorkspace else {
            toasts.show(ConnectionStore.viewerReadOnlyMessage, style: .danger)
            return
        }
        guard connection.repository != nil else { return }
        let previousStatus = routine.status
        let nextStatus = routine.isPaused ? "active" : "paused"
        if let index = routines?.firstIndex(where: { $0.id == routine.id }) {
            routines?[index].status = nextStatus
            generation += 1
        }
        await act(
            on: routine,
            failure: "Couldn't update \(routine.name)",
            onFailure: {
                if let index = self.routines?.firstIndex(where: { $0.id == routine.id }) {
                    self.routines?[index].status = previousStatus
                }
            }
        ) {
            try await $0.setRoutineStatus(id: routine.id, status: nextStatus)
        }
    }

    func run(_ routine: BotRoutine) async {
        await act(on: routine, failure: "Couldn't run \(routine.name)") {
            try await $0.runRoutine(id: routine.id)
        }
    }

    func delete(_ routine: BotRoutine) async {
        await act(on: routine, failure: "Couldn't delete \(routine.name)") {
            try await $0.deleteRoutine(id: routine.id)
        }
    }

    /// Acts on a routine, then reloads all it can change, as the desktop
    /// does whether the action worked or not: the panel, the routine's runs
    /// and the bot list.
    private func act(
        on routine: BotRoutine,
        failure: String,
        onFailure: (() -> Void)? = nil,
        _ request: @MainActor (any SessionRepository) async throws -> Void
    ) async {
        guard connection.canWriteWorkspace else {
            toasts.show(ConnectionStore.viewerReadOnlyMessage, style: .danger)
            return
        }
        if case let .failure(error) = await attempt(request) {
            onFailure?()
            toasts.show("\(failure): \(error.localizedDescription)", style: .danger)
        }
        generation += 1
        async let lists: Void = load(.routines)
        async let runs: Void = loadRuns(routine.id)
        async let bots: Void = routineChanged()
        _ = await (lists, runs, bots)
    }

    // MARK: Files

    /// The person's draft of a file: an edit left unsaved earlier, or the
    /// file as it now is.
    func draft(_ name: BotFileName) async throws -> BotFileDraft {
        if let draft = drafts[name], draft.isPending {
            return draft
        }
        // A draft starts with a fresh version. A pending identity-tab
        // request must not overwrite it after the editor opens.
        loads[.identity] = nil
        files = try await readFiles()
        guard let file = files?[name] else { throw APIError.invalidResponse }
        let draft = BotFileDraft(file: file, botID: botID, connection: connection) { [weak self] file in
            self?.files?[file.name] = file
        }
        drafts[name] = draft
        return draft
    }

    private func attempt<Value>(_ request: @MainActor (any SessionRepository) async throws -> Value) async -> Result<Value, any Error> {
        guard let repository = connection.repository else {
            return .failure(APIError.missingRepository)
        }
        do {
            return .success(try await request(repository))
        } catch {
            return .failure(error)
        }
    }
}

/// The text being edited in a bot's file and how its saving stands. Only
/// the person's edits are saved, each over the version read, so the bot's
/// own writes meanwhile are never overwritten unseen. Saves are chained, so
/// each goes over the version the one before it wrote.
@MainActor
@Observable
final class BotFileDraft {
    enum State: Equatable {
        case saved
        case saving
        /// The bot changed the file since it was read.
        case conflict
        case failed(String)
    }

    private(set) var text: String
    private(set) var state = State.saved
    /// The file as last read or written, which discarding returns to.
    private var savedFile: BotFile
    private var edited = false
    private var pending: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private let botID: String
    private let connection: ConnectionStore
    /// The file as read or written, for those that show it.
    private let onFile: (BotFile) -> Void

    init(file: BotFile, botID: String, connection: ConnectionStore, onFile: @escaping (BotFile) -> Void) {
        text = file.content
        savedFile = file
        self.botID = botID
        self.connection = connection
        self.onFile = onFile
    }

    /// The draft holds what the file does not yet: an edit unsaved, or one
    /// being saved.
    var isPending: Bool {
        edited || state == .saving
    }

    var statusLabel: String? {
        switch state {
        case .saved: nil
        case .saving: "Saving…"
        case .conflict: "Not saved"
        case .failed: "Couldn't save"
        }
    }

    /// Saves 0.8s after the person stops typing; while the bot's newer
    /// version waits for a choice, nothing saves by itself.
    func edit(_ next: String) {
        guard connection.canWriteWorkspace else { return }
        guard next != text else { return }
        text = next
        edited = true
        pending?.cancel()
        guard state != .conflict else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    func save() async {
        pending?.cancel()
        let previous = chain
        let next = Task {
            await previous?.value
            await saveEdit()
        }
        chain = next
        await next.value
    }

    /// Drops the person's edit for the text last read or written.
    func discard() {
        pending?.cancel()
        text = savedFile.content
        edited = false
        state = .saved
    }

    /// Drops the person's edit for the file as the bot left it.
    func takeTheirs() async {
        guard let current = await latest() else { return }
        savedFile = current
        discard()
    }

    /// Saves the person's edit over the bot's newer version.
    func keepMine() async {
        guard connection.canWriteWorkspace else {
            state = .failed(ConnectionStore.viewerReadOnlyMessage)
            return
        }
        guard let current = await latest() else { return }
        savedFile = current
        edited = true
        await save()
    }

    private func saveEdit() async {
        guard connection.canWriteWorkspace else {
            edited = false
            state = .failed(ConnectionStore.viewerReadOnlyMessage)
            return
        }
        guard edited else { return }
        edited = false
        state = .saving
        let content = text
        do {
            let saved = try await repository().botFiles.save(botID: botID, file: savedFile, content: content)
            savedFile = saved
            state = edited ? .saving : .saved
            onFile(saved)
        } catch let APIError.http(status, _) where status == 409 {
            edited = true
            state = .conflict
        } catch {
            edited = true
            state = .failed(error.localizedDescription)
        }
    }

    /// The file as it is now; a failed read keeps the edit and says why.
    private func latest() async -> BotFile? {
        do {
            let files = try await repository().botFiles.list(botID: botID)
            guard let current = files.first(where: { $0.name == savedFile.name }) else {
                throw APIError.invalidResponse
            }
            onFile(current)
            return current
        } catch {
            state = .failed(error.localizedDescription)
            return nil
        }
    }

    private func repository() throws -> any SessionRepository {
        guard let repository = connection.repository else {
            throw APIError.missingRepository
        }
        return repository
    }
}
