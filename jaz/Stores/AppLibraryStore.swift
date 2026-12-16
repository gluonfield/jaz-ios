import Foundation
import Observation

/// The published apps of the connected server, local or Cloud: the library's
/// list, each board's tiles, and the entry file every opened app shows.
@MainActor
@Observable
final class AppLibraryStore {
    enum ContentState: Equatable {
        case loading(Task<AppContent, Error>)
        case loaded(AppContent)
        case failed(String)
    }

    /// What one server's library holds. Another connection starts another,
    /// so nothing read from the last server is shown for the next.
    @Observable
    fileprivate final class Library {
        struct ListLoad {
            let task: Task<[PublishedApp], Error>
            var created: [PublishedApp] = []
        }

        let repository: any AppLibraryRepository
        var apps: [PublishedApp] = []
        var hasLoaded = false
        var listLoad: ListLoad?
        var listError: String?
        var boards: [String: BoardView] = [:]
        var boardErrors: [String: String] = [:]
        var boardLoads: [String: Task<BoardView, Error>] = [:]
        var contents: [AppContentSource: ContentState] = [:]
        var runningLoopIDs: Set<String> = []
        /// The apps saved from a thread: what its chat read from the
        /// server, and what was saved from it since.
        var threadApps: [String: [PublishedApp]] = [:]
        /// The app each approved draft became, by the draft's id.
        var savedDrafts: [String: PublishedApp] = [:]

        init(repository: any AppLibraryRepository) {
            self.repository = repository
        }

        func cancelLoads() {
            listLoad?.task.cancel()
            for request in boardLoads.values {
                request.cancel()
            }
            for case let .loading(request) in contents.values {
                request.cancel()
            }
        }

        func upsert(_ app: PublishedApp) {
            if let index = apps.firstIndex(where: { $0.id == app.id }) {
                apps[index] = app
            } else {
                apps.insert(app, at: 0)
            }
        }
    }

    private let connection: ConnectionStore
    private let defaults: UserDefaults
    private var library: Library?
    /// The local servers known to have a library, kept so the menu offers
    /// Apps at launch, before the server has answered again.
    private var localLibraries: Set<String>
    private static let localLibrariesKey = "appLibraryServers"

    private var currentLibrary: Library? {
        guard let library, connection.appLibraryRepository === library.repository else { return nil }
        return library
    }

    private func library(for repository: any AppLibraryRepository) -> Library {
        if let library = currentLibrary { return library }
        library?.cancelLoads()
        let next = Library(repository: repository)
        library = next
        return next
    }

    var apps: [PublishedApp] { currentLibrary?.apps ?? [] }
    var hasLoaded: Bool { currentLibrary?.hasLoaded ?? false }
    var isLoading: Bool { currentLibrary?.listLoad != nil }
    var error: String? { currentLibrary?.listError }
    var boards: [String: BoardView] { currentLibrary?.boards ?? [:] }
    var contents: [AppContentSource: ContentState] { currentLibrary?.contents ?? [:] }
    var runningLoopIDs: Set<String> { currentLibrary?.runningLoopIDs ?? [] }
    /// The app each approved draft became, by the draft's id.
    var savedDrafts: [String: PublishedApp] { currentLibrary?.savedDrafts ?? [:] }

    /// Whether the person can save an app here: the server has a library, or
    /// may have one, and they are not a viewer.
    var canSaveApps: Bool {
        connection.appLibraryRepository != nil && connection.declaresAppLibrary != false && connection.canWriteWorkspace
    }

    /// Whether the connected server has a library to show. Cloud says so
    /// itself; a local server is known by having answered.
    var isAvailable: Bool {
        guard connection.appLibraryRepository != nil else { return false }
        return connection.declaresAppLibrary ?? localLibraries.contains(connection.baseURL)
    }

    init(connection: ConnectionStore, defaults: UserDefaults = .standard) {
        self.connection = connection
        self.defaults = defaults
        localLibraries = Set(defaults.stringArray(forKey: Self.localLibrariesKey) ?? [])
    }

    func reset() {
        library?.cancelLoads()
        library = nil
    }

    func app(id: String) -> PublishedApp? {
        apps.first { $0.id == id }
    }

    func refresh() async {
        let declared = connection.declaresAppLibrary
        guard let repo = connection.appLibraryRepository, declared != false else { return }
        let library = library(for: repo)
        guard library.listLoad == nil else { return }
        let request = Task { try await repo.publishedApps.list() }
        library.listLoad = .init(task: request)
        library.listError = nil
        defer { library.listLoad = nil }
        let answer = await request.result
        guard currentLibrary === library else { return }
        // nil: a local server from before the library, which has none to show.
        let found: [PublishedApp]?
        switch answer {
        case let .success(apps):
            found = apps
        case let .failure(error) where declared == nil && Self.isMissingRoute(error):
            found = nil
        case let .failure(error):
            library.listError = error.localizedDescription
            return
        }
        library.apps = found ?? []
        for app in (library.listLoad?.created ?? []).reversed() {
            library.upsert(app)
        }
        library.hasLoaded = true
        if declared == nil {
            rememberLocalLibrary(found != nil, at: repo.baseURL)
        }
    }

    private static func isMissingRoute(_ error: Error) -> Bool {
        guard case let APIError.http(status, _) = error else { return false }
        return [404, 405, 501].contains(status)
    }

    private func rememberLocalLibrary(_ available: Bool, at baseURL: String) {
        guard localLibraries.contains(baseURL) != available else { return }
        if available {
            localLibraries.insert(baseURL)
        } else {
            localLibraries.remove(baseURL)
        }
        defaults.set(localLibraries.sorted(), forKey: Self.localLibrariesKey)
    }

    @discardableResult
    func createBoard(name: String, visibility: String = "private") async throws -> PublishedApp {
        try await save { try await $0.createBoard(name: name.trimmed, visibility: visibility) }
    }

    /// The apps saved from a thread, once its chat has read them.
    func apps(savedFrom threadID: String) -> [PublishedApp] {
        currentLibrary?.threadApps[threadID] ?? []
    }

    /// Reads the apps saved from a thread. A chat shows what it already has
    /// when the read fails, so a failure is not reported.
    func loadApps(savedFrom threadID: String) async {
        guard let repo = connection.appLibraryRepository, connection.declaresAppLibrary != false else { return }
        let library = library(for: repo)
        guard let found = try? await repo.publishedApps.list(savedFrom: threadID), currentLibrary === library else { return }
        library.threadApps[threadID] = found
    }

    /// Saves an artifact or a document to the person's Artifacts in one step.
    @discardableResult
    func saveApp(_ bundle: AppBundleInput) async throws -> PublishedApp {
        let saved = try await save { try await $0.save(bundle) }
        if let threadID = bundle.sourceThreadID, let library = currentLibrary {
            library.threadApps[threadID, default: []].append(saved)
        }
        return saved
    }

    /// Saves a draft `create_artifact` staged, which is the person's approval
    /// of what it asks for.
    @discardableResult
    func saveDraft(_ draft: PendingAppDraft) async throws -> PublishedApp {
        let saved = try await save { try await $0.save(draft: draft) }
        currentLibrary?.savedDrafts[draft.draftID] = saved
        return saved
    }

    private func save(_ request: (PublishedAppsAPI) async throws -> PublishedApp) async throws -> PublishedApp {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.appLibraryRepository else { throw APIError.missingRepository }
        let library = library(for: repo)
        let saved = try await request(repo.publishedApps)
        guard currentLibrary === library else { throw CancellationError() }
        library.upsert(saved)
        library.listLoad?.created.append(saved)
        return saved
    }

    func refreshWidgets(installation: String) async {
        guard let repo = connection.appLibraryRepository else { return }
        let existing = ArtifactCatalog.sources.filter { $0.installation == installation }
        guard !existing.isEmpty else { return }
        let renewed = await withTaskGroup(of: ArtifactSource?.self) { group in
            for old in existing {
                group.addTask { @MainActor in
                    do {
                        return try await repo.publishedApps.widget(old.snapshot.id, installation: installation)
                    } catch APIError.http(let code, _) where [401, 403, 404].contains(code) {
                        return nil
                    } catch {
                        return old
                    }
                }
            }
            var result: [String: ArtifactSource] = [:]
            for await source in group {
                if let source { result[source.id] = source }
            }
            return result
        }
        guard !Task.isCancelled, connection.appLibraryRepository === repo else { return }
        let sources = ArtifactCatalog.sources.compactMap { source in
            existing.contains { $0.grant.ticket == source.grant.ticket } ? renewed[source.id] : source
        }
        try? ArtifactCatalog.save(sources)
    }

    func isLoadingBoard(id: String) -> Bool {
        currentLibrary?.boardLoads[id] != nil
    }

    func boardError(id: String) -> String? {
        guard connection.appLibraryRepository != nil else { return APIError.missingRepository.localizedDescription }
        return currentLibrary?.boardErrors[id]
    }

    func loadBoard(id: String, force: Bool = false) async {
        guard let repo = connection.appLibraryRepository else { return }
        let library = library(for: repo)
        guard force || library.boardLoads[id] == nil else { return }
        library.boardLoads[id]?.cancel()
        let request = Task { try await repo.publishedApps.board(id: id) }
        library.boardLoads[id] = request
        library.boardErrors[id] = nil
        defer {
            if library.boardLoads[id] == request {
                library.boardLoads[id] = nil
            }
        }
        do {
            let board = try await request.value
            guard currentLibrary === library, library.boardLoads[id] == request else { return }
            library.boards[id] = board
            if let index = library.apps.firstIndex(where: { $0.id == board.app.id }) {
                library.apps[index] = board.app
            }
            await withTaskGroup(of: Void.self) { group in
                for source in board.layout.tiles.compactMap(\.app.contentSource) {
                    group.addTask { @MainActor in
                        guard self.currentLibrary === library, library.boardLoads[id] == request else { return }
                        await self.loadContent(source)
                    }
                }
            }
        } catch {
            guard currentLibrary === library, library.boardLoads[id] == request else { return }
            library.boardErrors[id] = error.localizedDescription
        }
    }

    /// Reads an app's entry file once per bundle. A failed read can be retried.
    func loadContent(_ source: AppContentSource) async {
        guard let repo = connection.appLibraryRepository else { return }
        let library = library(for: repo)
        let request: Task<AppContent, Error>
        switch library.contents[source] {
        case .loaded:
            return
        case let .loading(pending):
            request = pending
        case .failed, nil:
            request = Task { try await repo.publishedApps.content(source) }
            library.contents[source] = .loading(request)
        }
        let result = await request.result
        guard currentLibrary === library, case .loading(request) = library.contents[source] else { return }
        switch result {
        case let .success(content): library.contents[source] = .loaded(content)
        case let .failure(error): library.contents[source] = .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func runTileLoop(loopID: String, boardID: String) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        guard let repo = connection.appLibraryRepository else {
            return APIError.missingRepository.localizedDescription
        }
        let library = library(for: repo)
        guard library.runningLoopIDs.insert(loopID).inserted else { return nil }
        defer { library.runningLoopIDs.remove(loopID) }
        do {
            try await repo.runRoutine(id: loopID)
            guard currentLibrary === library else { return nil }
            await loadBoard(id: boardID, force: true)
            return nil
        } catch {
            guard currentLibrary === library else { return nil }
            return error.localizedDescription
        }
    }
}
