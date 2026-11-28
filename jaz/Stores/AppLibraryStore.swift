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
    /// The local servers known to have a library, kept so the Apps home is
    /// there at launch, before the server has answered again.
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
        guard let repo = connection.appLibraryRepository, connection.declaresAppLibrary != false else { return }
        let library = library(for: repo)
        guard library.listLoad == nil else { return }
        let request = Task { try await repo.listApps() }
        library.listLoad = .init(task: request)
        library.listError = nil
        defer { library.listLoad = nil }
        do {
            let loaded = try await request.value
            guard currentLibrary === library else { return }
            library.apps = loaded
            for app in (library.listLoad?.created ?? []).reversed() {
                library.upsert(app)
            }
            library.hasLoaded = true
            rememberLocalLibrary(true, at: repo.baseURL)
        } catch {
            guard currentLibrary === library else { return }
            if connection.declaresAppLibrary == nil, Self.isMissingRoute(error) {
                // A local server from before the library has none to show.
                library.apps = []
                rememberLocalLibrary(false, at: repo.baseURL)
            } else {
                library.listError = error.localizedDescription
            }
        }
    }

    private static func isMissingRoute(_ error: Error) -> Bool {
        guard case let APIError.http(status, _) = error else { return false }
        return [404, 405, 501].contains(status)
    }

    private func rememberLocalLibrary(_ available: Bool, at baseURL: String) {
        guard connection.declaresAppLibrary == nil, localLibraries.contains(baseURL) != available else { return }
        if available {
            localLibraries.insert(baseURL)
        } else {
            localLibraries.remove(baseURL)
        }
        defaults.set(localLibraries.sorted(), forKey: Self.localLibrariesKey)
    }

    @discardableResult
    func createBoard(name: String, visibility: String = "private") async throws -> PublishedApp {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.appLibraryRepository else { throw APIError.missingRepository }
        let library = library(for: repo)
        let created = try await repo.createBoard(name: name.trimmed, visibility: visibility)
        guard currentLibrary === library else { throw CancellationError() }
        library.upsert(created)
        library.listLoad?.created.append(created)
        return created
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
        let request = Task { try await repo.boardDetail(id: id) }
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
                for source in board.layout.tiles.compactMap(\.contentSource) {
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

    /// Reads an app's entry file. A published version never changes, so one
    /// read serves every view of it; a failed read is tried again when asked.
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
            request = Task { try await repo.appContent(source) }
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
