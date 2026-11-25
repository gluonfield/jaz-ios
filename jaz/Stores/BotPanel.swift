import Foundation
import Observation

/// One bot's panel: what it does, its routines and their runs, and its
/// AGENTS.md and MEMORY.md. It is kept between openings, as are edits to
/// the files not saved yet, so leaving the editor loses nothing.
@MainActor
@Observable
final class BotPanel {
    let botID: String
    /// Newest first; nil until loaded.
    private(set) var activity: BotActivityResponse?
    private(set) var routines: [BotRoutine]?
    private(set) var files: [BotFileName: BotFile]?
    /// Each routine's recent runs, once its page has loaded them.
    private(set) var runs: [String: [RoutineRun]] = [:]
    /// Why the last load failed; what was loaded before stays shown.
    private(set) var loadError: String?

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

    /// Something runs now: a side chat, or a routine queued or running.
    var isBusy: Bool {
        activity?.items?.contains(where: \.isRunning) == true ||
            activity?.owed?.contains(where: \.isRunning) == true ||
            routines?.contains { $0.lastRunStatus?.isActive == true } == true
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

    /// Loads what the panel lists, then again every `seconds`, as the
    /// desktop does: 3s while the bot is busy, otherwise 15s.
    func keepLoaded(every seconds: Double) async {
        await repeatUntilCancelled(every: seconds, load)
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

    /// Loads the files when the panel opens; saves keep them current after.
    func loadFiles() async {
        do {
            try await fetchFiles()
        } catch {
            fail(error)
        }
    }

    func reload() async {
        async let lists: Void = load()
        async let files: Void = loadFiles()
        _ = await (lists, files)
    }

    private func load() async {
        let started = generation
        async let activity = attempt {
            let loaded = try await $0.botActivity(botID: self.botID)
            if !Task.isCancelled, started == self.generation, self.activity != loaded {
                self.activity = loaded
            }
        }
        async let routines = attempt {
            let loaded = try await $0.botRoutines(botID: self.botID)
            if !Task.isCancelled, started == self.generation, self.routines != loaded {
                self.routines = loaded
            }
        }
        let (loadedActivity, loadedRoutines) = await (activity, routines)
        guard !Task.isCancelled, started == generation else { return }
        do {
            _ = try loadedActivity.get()
            _ = try loadedRoutines.get()
            if loadError != nil {
                loadError = nil
            }
        } catch {
            fail(error)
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

    private func fetchFiles() async throws {
        let loaded = try await attempt { try await $0.botFiles(botID: self.botID) }.get()
        let byName = Dictionary(loaded.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
        if files != byName {
            files = byName
        }
    }

    private func fail(_ error: any Error) {
        if loadError != error.localizedDescription {
            loadError = error.localizedDescription
        }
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
        async let lists: Void = load()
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
        try await fetchFiles()
        let file = files?[name] ?? BotFile(name: name, content: "", version: "")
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
    private var savedText: String
    private var version: String
    private var edited = false
    private var pending: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private let name: BotFileName
    private let botID: String
    private let connection: ConnectionStore
    /// The file as read or written, for those that show it.
    private let onFile: (BotFile) -> Void

    init(file: BotFile, botID: String, connection: ConnectionStore, onFile: @escaping (BotFile) -> Void) {
        text = file.content
        savedText = file.content
        version = file.version
        name = file.name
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
        text = savedText
        edited = false
        state = .saved
    }

    /// Drops the person's edit for the file as the bot left it.
    func takeTheirs() async {
        guard let current = await latest() else { return }
        version = current.version
        savedText = current.content
        discard()
    }

    /// Saves the person's edit over the bot's newer version.
    func keepMine() async {
        guard connection.canWriteWorkspace else {
            state = .failed(ConnectionStore.viewerReadOnlyMessage)
            return
        }
        guard let current = await latest() else { return }
        version = current.version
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
            let saved = try await repository().saveBotFile(botID: botID, name: name, content: content, version: version)
            version = saved.version
            savedText = content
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
            let files = try await repository().botFiles(botID: botID)
            let current = files.first { $0.name == name } ?? BotFile(name: name, content: "", version: "")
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
