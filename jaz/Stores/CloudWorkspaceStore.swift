import Foundation
import Observation

enum CloudSpaceFilter: Hashable, Sendable {
    case all
    case personal
    case space(String)

    var spaceID: String? {
        if case let .space(id) = self {
            return id
        }
        return nil
    }
}

@MainActor
@Observable
final class CloudWorkspaceStore {
    enum TileState: Equatable {
        case loading(Task<CloudBoardTileContent, Error>)
        case loaded(CloudBoardTileContent)
        case failed(String)
    }

    @Observable
    fileprivate final class BoardContent {
        struct ListLoad {
            let task: Task<[CloudApp], Error>
            var created: [CloudApp] = []
        }

        let repository: any CloudWorkspaceRepository
        var apps: [CloudApp] = []
        var listLoad: ListLoad?
        var listError: String?
        var details: [String: CloudBoardView] = [:]
        var errors: [String: String] = [:]
        var loads: [String: Task<CloudBoardView, Error>] = [:]
        var tiles: [CloudBoardTile.ContentSource: TileState] = [:]
        var runningLoopIDs: Set<String> = []

        init(repository: any CloudWorkspaceRepository) {
            self.repository = repository
        }

        func cancelLoads() {
            listLoad?.task.cancel()
            for request in loads.values {
                request.cancel()
            }
            for case let .loading(request) in tiles.values {
                request.cancel()
            }
        }

        func upsert(_ app: CloudApp) {
            if let index = apps.firstIndex(where: { $0.id == app.id }) {
                apps[index] = app
            } else {
                apps.insert(app, at: 0)
            }
        }
    }

    private let connection: ConnectionStore
    private var boardContent: BoardContent?

    private var currentBoardContent: BoardContent? {
        guard let boardContent, connection.cloudRepository === boardContent.repository else { return nil }
        return boardContent
    }

    private func boardContent(for repository: any CloudWorkspaceRepository) -> BoardContent {
        if let content = currentBoardContent { return content }
        boardContent?.cancelLoads()
        let content = BoardContent(repository: repository)
        boardContent = content
        return content
    }

    private(set) var spaces: [CloudSpace] = []
    var boards: [CloudApp] { currentBoardContent?.apps ?? [] }
    var boardDetails: [String: CloudBoardView] { currentBoardContent?.details ?? [:] }
    var tiles: [CloudBoardTile.ContentSource: TileState] { currentBoardContent?.tiles ?? [:] }
    var isLoadingBoards: Bool { currentBoardContent?.listLoad != nil }
    var boardsError: String? { currentBoardContent?.listError }
    var runningLoopIDs: Set<String> { currentBoardContent?.runningLoopIDs ?? [] }

    private(set) var isLoadingSpaces = false

    var spacesError: String?
    var selectedSpaceFilter: CloudSpaceFilter = .all

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        boardContent?.cancelLoads()
        boardContent = nil
        spaces = []
        isLoadingSpaces = false
        spacesError = nil
        selectedSpaceFilter = .all
    }

    func refreshAll() async {
        guard connection.isCloud else { return }
        async let spacesRefresh: Void = refreshSpaces()
        async let boardsRefresh: Void = refreshBoards()
        _ = await (spacesRefresh, boardsRefresh)
    }

    func refreshSpaces() async {
        guard let repo = connection.cloudRepository else { return }
        guard !isLoadingSpaces else { return }
        isLoadingSpaces = true
        spacesError = nil
        defer { isLoadingSpaces = false }
        do {
            let loaded = try await repo.listSpaces()
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            spaces = loaded.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if case let .space(id) = selectedSpaceFilter,
               !spaces.contains(where: { $0.id == id }) {
                selectedSpaceFilter = .all
            }
        } catch {
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            spacesError = error.localizedDescription
        }
    }

    @discardableResult
    func createSpace(name: String, visibility: String = "team") async throws -> CloudSpace {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.cloudRepository else { throw APIError.missingRepository }
        let trimmed = name.trimmed
        let created = try await repo.createSpace(name: trimmed, visibility: visibility)
        if !spaces.contains(where: { $0.id == created.id }) {
            spaces.append(created)
            spaces.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return created
    }

    func refreshBoards() async {
        guard let repo = connection.cloudRepository else { return }
        let content = boardContent(for: repo)
        guard content.listLoad == nil else { return }
        let request = Task { try await repo.listBoards() }
        content.listLoad = .init(task: request)
        content.listError = nil
        defer { content.listLoad = nil }
        do {
            let loaded = try await request.value
            guard currentBoardContent === content else { return }
            content.apps = loaded
            for app in (content.listLoad?.created ?? []).reversed() {
                content.upsert(app)
            }
        } catch {
            guard currentBoardContent === content else { return }
            content.listError = error.localizedDescription
        }
    }

    @discardableResult
    func createBoard(name: String, visibility: String = "private") async throws -> CloudApp {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.cloudRepository else { throw APIError.missingRepository }
        let content = boardContent(for: repo)
        let trimmed = name.trimmed
        let created = try await repo.createBoard(name: trimmed, visibility: visibility)
        guard currentBoardContent === content else { throw CancellationError() }
        content.upsert(created)
        content.listLoad?.created.append(created)
        return created
    }

    func isLoadingBoard(id: String) -> Bool {
        currentBoardContent?.loads[id] != nil
    }

    func boardDetailError(id: String) -> String? {
        guard connection.cloudRepository != nil else { return APIError.missingRepository.localizedDescription }
        return currentBoardContent?.errors[id]
    }

    func loadBoard(id: String, force: Bool = false) async {
        guard let repo = connection.cloudRepository else { return }
        let content = boardContent(for: repo)
        guard force || content.loads[id] == nil else { return }
        content.loads[id]?.cancel()
        let request = Task { try await repo.boardDetail(id: id) }
        content.loads[id] = request
        content.errors[id] = nil
        defer {
            if content.loads[id] == request {
                content.loads[id] = nil
            }
        }
        do {
            let detail = try await request.value
            guard currentBoardContent === content, content.loads[id] == request else { return }
            content.details[id] = detail
            if let index = content.apps.firstIndex(where: { $0.id == detail.app.id }) {
                content.apps[index] = detail.app
            }
            await withTaskGroup(of: Void.self) { group in
                for source in detail.layout.tiles.compactMap(\.contentSource) {
                    group.addTask { @MainActor in
                        guard self.currentBoardContent === content, content.loads[id] == request else { return }
                        await self.loadTileContent(source)
                    }
                }
            }
        } catch {
            guard currentBoardContent === content, content.loads[id] == request else { return }
            content.errors[id] = error.localizedDescription
        }
    }

    func loadTileContent(_ source: CloudBoardTile.ContentSource) async {
        guard let content = currentBoardContent else { return }
        let request: Task<CloudBoardTileContent, Error>
        switch content.tiles[source] {
        case .loaded:
            return
        case let .loading(pending):
            request = pending
        case .failed, nil:
            request = Task { try await content.repository.boardTileContent(source) }
            content.tiles[source] = .loading(request)
        }
        let result = await request.result
        guard currentBoardContent === content, case .loading(request) = content.tiles[source] else { return }
        switch result {
        case let .success(tile): content.tiles[source] = .loaded(tile)
        case let .failure(error): content.tiles[source] = .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func runWidgetLoop(loopID: String, boardID: String) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        guard let repo = connection.cloudRepository else {
            return APIError.missingRepository.localizedDescription
        }
        let content = boardContent(for: repo)
        guard content.runningLoopIDs.insert(loopID).inserted else { return nil }
        defer { content.runningLoopIDs.remove(loopID) }
        do {
            try await repo.runRoutine(id: loopID)
            guard currentBoardContent === content else { return nil }
            await loadBoard(id: boardID, force: true)
            return nil
        } catch {
            guard currentBoardContent === content else { return nil }
            return error.localizedDescription
        }
    }

    func spaceName(for id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return spaces.first { $0.id == id }?.name
    }

    func filteredItems(_ items: [SessionListItem]) -> [SessionListItem] {
        switch selectedSpaceFilter {
        case .all:
            items
        case .personal:
            items.filter { $0.session.spaceID?.trimmed.isEmpty ?? true }
        case let .space(spaceID):
            items.filter { $0.session.spaceID == spaceID }
        }
    }
}
