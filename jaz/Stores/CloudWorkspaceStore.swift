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
        let repository: any CloudWorkspaceRepository
        var details: [String: CloudBoardView] = [:]
        var errors: [String: String] = [:]
        var loads: [String: Task<CloudBoardView, Error>] = [:]
        var tiles: [CloudBoardTile.ContentSource: TileState] = [:]

        init(repository: any CloudWorkspaceRepository) {
            self.repository = repository
        }

        func cancelLoads() {
            for request in loads.values {
                request.cancel()
            }
            for case let .loading(request) in tiles.values {
                request.cancel()
            }
        }
    }

    private let connection: ConnectionStore
    private var boardContent: BoardContent?

    private var currentBoardContent: BoardContent? {
        guard let boardContent, connection.cloudRepository === boardContent.repository else { return nil }
        return boardContent
    }

    private(set) var spaces: [CloudSpace] = []
    private(set) var boards: [CloudApp] = []
    var boardDetails: [String: CloudBoardView] { currentBoardContent?.details ?? [:] }
    var tiles: [CloudBoardTile.ContentSource: TileState] { currentBoardContent?.tiles ?? [:] }

    private(set) var isLoadingSpaces = false
    private(set) var isLoadingBoards = false
    private(set) var runningLoopIDs: Set<String> = []

    var spacesError: String?
    var boardsError: String?
    var selectedSpaceFilter: CloudSpaceFilter = .all

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        boardContent?.cancelLoads()
        boardContent = nil
        spaces = []
        boards = []
        isLoadingSpaces = false
        isLoadingBoards = false
        runningLoopIDs = []
        spacesError = nil
        boardsError = nil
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
        guard !isLoadingBoards else { return }
        isLoadingBoards = true
        boardsError = nil
        defer { isLoadingBoards = false }
        do {
            let loaded = try await repo.listBoards()
            guard connection.cloudRepository === repo else { return }
            boards = loaded
        } catch {
            guard connection.cloudRepository === repo else { return }
            boardsError = error.localizedDescription
        }
    }

    @discardableResult
    func createBoard(name: String, visibility: String = "private") async throws -> CloudApp {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.cloudRepository else { throw APIError.missingRepository }
        let trimmed = name.trimmed
        let created = try await repo.createBoard(name: trimmed, visibility: visibility)
        guard connection.cloudRepository === repo else { throw CancellationError() }
        if let index = boards.firstIndex(where: { $0.id == created.id }) {
            boards[index] = created
        } else {
            boards.insert(created, at: 0)
        }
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
        if currentBoardContent == nil {
            boardContent?.cancelLoads()
            boardContent = BoardContent(repository: repo)
        }
        guard let content = currentBoardContent, force || content.loads[id] == nil else { return }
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
            if let index = boards.firstIndex(where: { $0.id == detail.app.id }) {
                boards[index] = detail.app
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
        guard !runningLoopIDs.contains(loopID) else { return nil }
        runningLoopIDs.insert(loopID)
        defer { runningLoopIDs.remove(loopID) }
        do {
            try await repo.runRoutine(id: loopID)
            await loadBoard(id: boardID, force: true)
            return nil
        } catch {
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
