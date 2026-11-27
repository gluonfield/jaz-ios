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
    private let connection: ConnectionStore

    private(set) var spaces: [CloudSpace] = []
    private(set) var boards: [CloudBoard] = []
    private(set) var boardDetails: [String: CloudBoardDetail] = [:]
    private(set) var tileContent: [CloudBoardItem.ContentSource: CloudBoardTileContent] = [:]
    private(set) var loadingTileSources: Set<CloudBoardItem.ContentSource> = []
    private(set) var tileErrors: [CloudBoardItem.ContentSource: String] = [:]

    private(set) var isLoadingSpaces = false
    private(set) var isLoadingBoards = false
    private(set) var loadingBoardIDs: Set<String> = []
    private(set) var runningLoopIDs: Set<String> = []

    var spacesError: String?
    var boardsError: String?
    var boardDetailErrors: [String: String] = [:]
    var selectedSpaceFilter: CloudSpaceFilter = .all

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func reset() {
        spaces = []
        boards = []
        boardDetails = [:]
        tileContent = [:]
        loadingTileSources = []
        tileErrors = [:]
        isLoadingSpaces = false
        isLoadingBoards = false
        loadingBoardIDs = []
        runningLoopIDs = []
        spacesError = nil
        boardsError = nil
        boardDetailErrors = [:]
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
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            boards = loaded
        } catch {
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            boardsError = error.localizedDescription
        }
    }

    @discardableResult
    func createBoard(name: String, visibility: String = "private") async throws -> CloudBoard {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.cloudRepository else { throw APIError.missingRepository }
        let trimmed = name.trimmed
        let created = try await repo.createBoard(name: trimmed, visibility: visibility)
        if let index = boards.firstIndex(where: { $0.id == created.id }) {
            boards[index] = created
        } else {
            boards.insert(created, at: 0)
        }
        return created
    }

    func loadBoard(id: String, force: Bool = false) async {
        guard let repo = connection.cloudRepository else {
            boardDetailErrors[id] = APIError.missingRepository.localizedDescription
            return
        }
        guard force || !loadingBoardIDs.contains(id) else { return }
        loadingBoardIDs.insert(id)
        boardDetailErrors[id] = nil
        defer { loadingBoardIDs.remove(id) }
        do {
            let detail = try await repo.boardDetail(id: id)
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            boardDetails[id] = detail
            if let index = boards.firstIndex(where: { $0.id == detail.board.id }) {
                boards[index] = detail.board
            }
            await withTaskGroup(of: Void.self) { group in
                for source in detail.items.compactMap(\.contentSource) {
                    group.addTask { @MainActor in
                        await self.loadTileContent(source, force: force)
                    }
                }
            }
        } catch {
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            boardDetailErrors[id] = error.localizedDescription
        }
    }

    func loadTileContent(_ source: CloudBoardItem.ContentSource, force: Bool = false) async {
        guard let repo = connection.cloudRepository else { return }
        if !force, tileContent[source] != nil {
            return
        }
        guard loadingTileSources.insert(source).inserted else { return }
        tileErrors[source] = nil
        defer { loadingTileSources.remove(source) }
        do {
            let content = try await repo.boardTileContent(source)
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            tileContent[source] = content
        } catch {
            guard connection.cloudRepository?.baseURL == repo.baseURL else { return }
            tileErrors[source] = error.localizedDescription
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
