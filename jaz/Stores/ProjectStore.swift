import Foundation
import Observation

/// Unified reactive store for canonical Projects across both Local Jaz and Jaz Cloud,
/// backed by the workspace-isolated SQLite3 WAL cache with transparent older-server fallback.
@MainActor
@Observable
final class ProjectStore {
    struct DocumentKey: Hashable, Sendable {
        let projectID: String
        let kind: ProjectDocumentKind
    }

    struct FilesKey: Hashable, Sendable {
        let projectID: String
        let dirPath: String
    }

    let connection: ConnectionStore
    let cache: any ThreadCache

    @ObservationIgnored var onProjectDeleted: ((String) -> Void)?

    private(set) var projects: [JazProject] = []
    private(set) var archivedProjects: [JazProject] = []
    private(set) var isLegacyFallback = false
    private(set) var hasLoadedProjects = false
    private(set) var isLoading = false
    private(set) var isLoadingArchived = false
    var error: String?
    var archivedError: String?

    private(set) var detailsByID: [String: JazProject] = [:]
    private(set) var documentsByKey: [DocumentKey: ProjectDocument] = [:]
    private(set) var filesByKey: [FilesKey: [ProjectFileEntry]] = [:]
    var overviewsByID: [String: ProjectOverview] = [:]
    private(set) var loadingDetails: Set<String> = []
    private(set) var loadingDocuments: Set<DocumentKey> = []
    private(set) var loadingFiles: Set<FilesKey> = []
    var loadingOverviews: Set<String> = []
    var overviewUnsupportedProjectIDs: Set<String> = []
    var overviewSSEConnectedProjectIDs: Set<String> = []
    var detailErrors: [String: String] = [:]
    var documentErrors: [DocumentKey: String] = [:]
    var fileErrors: [FilesKey: String] = [:]
    var overviewErrors: [String: String] = [:]

    private(set) var orgMembers: [CloudOrgMember] = []
    private(set) var isLoadingOrgMembers = false

    private var refreshInFlight = false
    private var archivedRefreshInFlight = false
    var mutationEpoch = 0

    init(connection: ConnectionStore, cache: any ThreadCache) {
        self.connection = connection
        self.cache = cache
        hydrateListsFromCache()
    }

    // MARK: - Scope & Lifecycle

    func reloadForActiveScope() {
        mutationEpoch += 1
        cache.switchScope()
        clearInMemoryDetails()
        hydrateListsFromCache()
    }

    func reset() {
        mutationEpoch += 1
        projects = []
        archivedProjects = []
        isLegacyFallback = false
        hasLoadedProjects = false
        isLoading = false
        isLoadingArchived = false
        error = nil
        archivedError = nil
        refreshInFlight = false
        archivedRefreshInFlight = false
        clearInMemoryDetails()
    }

    private func clearInMemoryDetails() {
        detailsByID = [:]
        documentsByKey = [:]
        filesByKey = [:]
        overviewsByID = [:]
        loadingDetails = []
        loadingDocuments = []
        loadingFiles = []
        loadingOverviews = []
        overviewUnsupportedProjectIDs = []
        overviewSSEConnectedProjectIDs = []
        detailErrors = [:]
        documentErrors = [:]
        fileErrors = [:]
        overviewErrors = [:]
        orgMembers = []
        isLoadingOrgMembers = false
    }

    private func hydrateListsFromCache() {
        let cachedActive = cache.projects(archived: false)
        let cachedArchived = cache.projects(archived: true)
        projects = JazProject.sorted(cachedActive)
        archivedProjects = JazProject.sorted(cachedArchived)
        isLegacyFallback = !connection.isCloud && cachedActive.contains(where: \.isLegacyFolder)
        hasLoadedProjects = !cachedActive.isEmpty
        error = nil
        archivedError = nil
    }

    // MARK: - Queries & Permissions

    var supportsCanonicalProjects: Bool {
        if connection.isCloud {
            return connection.supportsSpaces
        }
        return !isLegacyFallback
    }

    func project(for id: String?) -> JazProject? {
        guard let id = id?.trimmed.nilIfEmpty else { return nil }
        if let detail = detailsByID[id] { return detail }
        if let active = projects.first(where: { $0.id == id }) { return active }
        if let archived = archivedProjects.first(where: { $0.id == id }) { return archived }
        return nil
    }

    func projectName(for id: String?) -> String? {
        project(for: id)?.name
    }

    func canStartChat(in projectID: String?) -> Bool {
        guard connection.canWriteWorkspace else { return false }
        guard let project = project(for: projectID) else { return true }
        return project.canContribute && !project.archived
    }

    func canManage(_ project: JazProject) -> Bool {
        connection.canWriteWorkspace && project.canManage
    }

    func canEdit(_ project: JazProject, document kind: ProjectDocumentKind) -> Bool {
        guard connection.canWriteWorkspace else { return false }
        switch kind {
        case .instructions:
            return project.canEditInstructions
        case .memory:
            return project.canEditMemory
        }
    }

    func canEditFiles(in project: JazProject) -> Bool {
        connection.canWriteWorkspace && project.canEditFiles
    }

    @discardableResult
    func hydrateProject(id: String) -> JazProject? {
        if let existing = detailsByID[id] {
            return existing
        }
        if let cached = cache.projectDetail(for: id) {
            detailsByID[id] = cached
            return cached
        }
        return project(for: id)
    }

    @discardableResult
    func hydrateDocument(projectID: String, kind: ProjectDocumentKind) -> ProjectDocument? {
        let key = DocumentKey(projectID: projectID, kind: kind)
        if let existing = documentsByKey[key] {
            return existing
        }
        if let cached = cache.projectDocument(projectID: projectID, kind: kind) {
            documentsByKey[key] = cached
            return cached
        }
        return nil
    }

    @discardableResult
    func hydrateFiles(projectID: String, dirPath: String = "") -> [ProjectFileEntry]? {
        let key = FilesKey(projectID: projectID, dirPath: dirPath)
        if let existing = filesByKey[key] {
            return existing
        }
        if let cached = cache.projectFiles(projectID: projectID, dirPath: dirPath) {
            filesByKey[key] = cached
            return cached
        }
        return nil
    }

    // MARK: - Project List & Detail

    func refresh(includeArchived: Bool = false) async {
        if connection.isCloud && !connection.supportsSpaces {
            projects = []
            archivedProjects = []
            isLegacyFallback = false
            hasLoadedProjects = true
            return
        }
        guard let repo = connection.repository else { return }
        guard !refreshInFlight else { return }
        let startEpoch = mutationEpoch
        refreshInFlight = true
        isLoading = true
        error = nil
        defer {
            isLoading = false
            refreshInFlight = false
        }
        do {
            let result = try await repo.listUnifiedProjects(archived: false)
            guard connection.repository === repo, mutationEpoch == startEpoch else { return }
            isLegacyFallback = result.isLegacyFallback
            let sorted = JazProject.sorted(result.projects)
            projects = sorted
            hasLoadedProjects = true
            cache.setProjects(sorted, archived: false)
            if includeArchived && !result.isLegacyFallback {
                await refreshArchived()
            }
        } catch {
            guard connection.repository === repo else { return }
            self.error = error.localizedDescription
        }
    }

    func refreshArchived() async {
        guard supportsCanonicalProjects, let repo = connection.repository else { return }
        guard !archivedRefreshInFlight else { return }
        let startEpoch = mutationEpoch
        archivedRefreshInFlight = true
        isLoadingArchived = true
        archivedError = nil
        defer {
            isLoadingArchived = false
            archivedRefreshInFlight = false
        }
        do {
            let result = try await repo.listUnifiedProjects(archived: true)
            guard connection.repository === repo, mutationEpoch == startEpoch else { return }
            let sorted = JazProject.sorted(result.projects)
            archivedProjects = sorted
            cache.setProjects(sorted, archived: true)
        } catch {
            guard connection.repository === repo else { return }
            archivedError = error.localizedDescription
        }
    }

    @discardableResult
    func loadProject(id: String) async -> JazProject? {
        _ = hydrateProject(id: id)
        guard supportsCanonicalProjects, let repo = connection.repository else {
            return project(for: id)
        }
        let startEpoch = mutationEpoch
        loadingDetails.insert(id)
        detailErrors[id] = nil
        defer { loadingDetails.remove(id) }
        do {
            let loaded = try await repo.projectsAPI.get(id: id)
            guard connection.repository === repo, mutationEpoch == startEpoch else {
                return detailsByID[id] ?? project(for: id)
            }
            applyProjectRecord(loaded)
            return loaded
        } catch {
            guard connection.repository === repo else { return nil }
            detailErrors[id] = error.localizedDescription
            return detailsByID[id] ?? project(for: id)
        }
    }

    // MARK: - Create, Update, Archive, Delete

    @discardableResult
    func createProject(_ request: ProjectCreateRequest) async throws -> JazProject {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        var trimmed = request
        trimmed.name = request.name.trimmed
        trimmed.description = request.description?.trimmed
        trimmed.defaultModel = request.defaultModel?.trimmed
        let created = try await repo.projectsAPI.create(trimmed)
        guard connection.repository === repo else { return created }
        mutationEpoch += 1
        isLegacyFallback = false
        hasLoadedProjects = true
        applyProjectRecord(created)
        return created
    }

    @discardableResult
    func updateProject(id: String, patch: ProjectPatchRequest) async throws -> JazProject {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: id), !existing.canManage {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        let updated = try await repo.projectsAPI.update(id: id, patch: patch)
        guard connection.repository === repo else { return updated }
        mutationEpoch += 1
        applyProjectRecord(updated)
        return updated
    }

    /// Saves one setting changed on the project's page. A failure is reported
    /// as a toast and returns nil, so the page falls back to the stored value.
    @discardableResult
    func saveSetting(_ patch: ProjectPatchRequest, of id: String, reporting toasts: ToastStore) async -> JazProject? {
        do {
            return try await updateProject(id: id, patch: patch)
        } catch {
            toasts.show(error.localizedDescription, style: .danger)
            return nil
        }
    }

    @discardableResult
    func setArchived(id: String, archived: Bool) async throws -> JazProject {
        try await updateProject(id: id, patch: ProjectPatchRequest(archived: archived))
    }

    func setArchived(_ archived: Bool, of project: JazProject, reporting toasts: ToastStore) async {
        await report(archived ? "Archived" : "Unarchived", to: toasts) {
            try await self.setArchived(id: project.id, archived: archived)
        }
    }

    func setPaused(_ paused: Bool, of project: JazProject, reporting toasts: ToastStore) async {
        await report(paused ? "Paused" : "Resumed", to: toasts) {
            try await self.setPaused(id: project.id, paused: paused)
        }
    }

    private func report(_ done: String, to toasts: ToastStore, _ change: () async throws -> JazProject) async {
        do {
            toasts.show("\(done) \(try await change().name)")
        } catch {
            toasts.show(error.localizedDescription, style: .danger)
        }
    }

    func deleteProject(id: String) async throws {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: id), !existing.canManage {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        try await repo.projectsAPI.delete(id: id)
        guard connection.repository === repo else { return }
        mutationEpoch += 1
        projects.removeAll { $0.id == id }
        archivedProjects.removeAll { $0.id == id }
        detailsByID.removeValue(forKey: id)
        overviewsByID.removeValue(forKey: id)
        overviewErrors.removeValue(forKey: id)
        overviewUnsupportedProjectIDs.remove(id)
        overviewSSEConnectedProjectIDs.remove(id)
        for key in Array(documentsByKey.keys) where key.projectID == id {
            documentsByKey.removeValue(forKey: key)
        }
        for key in Array(filesByKey.keys) where key.projectID == id {
            filesByKey.removeValue(forKey: key)
        }
        cache.setProjects(projects, archived: false)
        cache.setProjects(archivedProjects, archived: true)
        cache.removeProject(id: id)
        onProjectDeleted?(id)
    }

    // MARK: - Instructions & Memory Documents

    @discardableResult
    func loadDocument(projectID: String, kind: ProjectDocumentKind) async -> ProjectDocument? {
        _ = hydrateDocument(projectID: projectID, kind: kind)
        guard supportsCanonicalProjects, let repo = connection.repository else {
            return documentsByKey[DocumentKey(projectID: projectID, kind: kind)]
        }
        let key = DocumentKey(projectID: projectID, kind: kind)
        let baseline = documentsByKey[key]
        loadingDocuments.insert(key)
        documentErrors[key] = nil
        defer { loadingDocuments.remove(key) }
        do {
            let doc = try await repo.projectsAPI.document(projectID: projectID, kind: kind)
            guard connection.repository === repo else { return nil }
            // A save or conflict response received during this read takes precedence.
            guard documentsByKey[key] == baseline else { return documentsByKey[key] }
            documentsByKey[key] = doc
            cache.setProjectDocument(doc, projectID: projectID, kind: kind)
            return doc
        } catch {
            guard connection.repository === repo else { return nil }
            documentErrors[key] = error.localizedDescription
            return documentsByKey[key]
        }
    }

    func saveDocument(
        projectID: String,
        kind: ProjectDocumentKind,
        content: String,
        expectedVersion: String
    ) async throws -> ProjectDocumentSaveOutcome {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: projectID), !canEdit(existing, document: kind) {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        let outcome = try await repo.projectsAPI.saveDocument(
            projectID: projectID,
            kind: kind,
            content: content,
            expectedVersion: expectedVersion
        )
        guard connection.repository === repo else { return outcome }
        let key = DocumentKey(projectID: projectID, kind: kind)
        switch outcome {
        case let .saved(saved):
            documentsByKey[key] = saved
            cache.setProjectDocument(saved, projectID: projectID, kind: kind)
        case let .conflict(current):
            if let current {
                documentsByKey[key] = current
                cache.setProjectDocument(current, projectID: projectID, kind: kind)
            }
        }
        return outcome
    }

    // MARK: - Canonical Project Files

    @discardableResult
    func loadFiles(projectID: String, dirPath: String = "") async -> [ProjectFileEntry] {
        let hydrated = hydrateFiles(projectID: projectID, dirPath: dirPath) ?? []
        guard supportsCanonicalProjects, let repo = connection.repository else {
            return hydrated
        }
        let key = FilesKey(projectID: projectID, dirPath: dirPath)
        loadingFiles.insert(key)
        fileErrors[key] = nil
        defer { loadingFiles.remove(key) }
        do {
            let entries = try await repo.projectsAPI.listFiles(projectID: projectID, path: dirPath)
            guard connection.repository === repo else { return hydrated }
            filesByKey[key] = entries
            cache.setProjectFiles(entries, projectID: projectID, dirPath: dirPath)
            return entries
        } catch {
            guard connection.repository === repo else { return hydrated }
            fileErrors[key] = error.localizedDescription
            return filesByKey[key] ?? hydrated
        }
    }

    func downloadFile(projectID: String, path: String) async throws -> Data {
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        return try await repo.projectsAPI.downloadFile(projectID: projectID, path: path)
    }

    @discardableResult
    func uploadFile(
        projectID: String,
        dirPath: String,
        fileName: String,
        data: Data,
        contentType: String
    ) async throws -> ProjectFileEntry {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: projectID), !canEditFiles(in: existing) {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        let relativePath = Self.joinPath(dirPath, fileName)
        let uploaded = try await repo.projectsAPI.uploadFile(
            projectID: projectID,
            path: relativePath,
            data: data,
            contentType: contentType
        )
        guard connection.repository === repo else { return uploaded }
        upsertFileEntry(uploaded, projectID: projectID, dirPath: dirPath)
        return uploaded
    }

    @discardableResult
    func createDirectory(projectID: String, dirPath: String, name: String) async throws -> ProjectFileEntry {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: projectID), !canEditFiles(in: existing) {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        let relativePath = Self.joinPath(dirPath, name.trimmed)
        let created = try await repo.projectsAPI.createDirectory(projectID: projectID, path: relativePath)
        guard connection.repository === repo else { return created }
        upsertFileEntry(created, projectID: projectID, dirPath: dirPath)
        return created
    }

    @discardableResult
    func renameFile(projectID: String, oldPath: String, newName: String, dirPath: String) async throws -> ProjectFileEntry {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: projectID), !canEditFiles(in: existing) {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        let parent = Self.parentPath(oldPath)
        let newPath = Self.joinPath(parent, newName.trimmed)
        let renamed = try await repo.projectsAPI.renameFile(projectID: projectID, oldPath: oldPath, newPath: newPath)
        guard connection.repository === repo else { return renamed }
        replaceFileEntry(oldPath: oldPath, with: renamed, projectID: projectID, dirPath: dirPath)
        return renamed
    }

    func deleteFile(projectID: String, path: String, dirPath: String) async throws {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: projectID), !canEditFiles(in: existing) {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        try await repo.projectsAPI.deleteFile(projectID: projectID, path: path)
        guard connection.repository === repo else { return }
        let key = FilesKey(projectID: projectID, dirPath: dirPath)
        if var entries = filesByKey[key] {
            entries.removeAll { $0.path == path }
            filesByKey[key] = entries
            cache.setProjectFiles(entries, projectID: projectID, dirPath: dirPath)
        }
    }

    // MARK: - Cloud Org Members

    func loadOrgMembers() async {
        guard connection.isCloud, let repo = connection.repository, !isLoadingOrgMembers else { return }
        isLoadingOrgMembers = true
        defer { isLoadingOrgMembers = false }
        if let members = try? await repo.projectsAPI.listOrgMembers(), connection.repository === repo {
            orgMembers = members.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
    }

    // MARK: - Helpers

    static func joinPath(_ dir: String, _ name: String) -> String {
        let trimmedDir = dir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedName = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmedDir.isEmpty ? trimmedName : "\(trimmedDir)/\(trimmedName)"
    }

    static func parentPath(_ path: String) -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 1 else { return "" }
        return parts.dropLast().joined(separator: "/")
    }

    func applyProjectRecord(_ project: JazProject) {
        detailsByID[project.id] = project
        cache.setProjectDetail(project)
        if var overview = overviewsByID[project.id], overview.project != project {
            overview.project = project
            overviewsByID[project.id] = overview
            cache.setProjectOverview(overview, for: project.id)
        }
        if project.archived {
            projects.removeAll { $0.id == project.id }
            upsert(project, in: &archivedProjects)
        } else {
            archivedProjects.removeAll { $0.id == project.id }
            upsert(project, in: &projects)
        }
        cache.setProjects(projects, archived: false)
        cache.setProjects(archivedProjects, archived: true)
    }

    private func upsert(_ project: JazProject, in list: inout [JazProject]) {
        if let index = list.firstIndex(where: { $0.id == project.id }) {
            list[index] = project
        } else {
            list.append(project)
        }
        list = JazProject.sorted(list)
    }

    private func upsertFileEntry(_ entry: ProjectFileEntry, projectID: String, dirPath: String) {
        let key = FilesKey(projectID: projectID, dirPath: dirPath)
        var entries = filesByKey[key] ?? []
        if let index = entries.firstIndex(where: { $0.path == entry.path }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
        let sorted = ProjectFileEntry.sorted(entries)
        filesByKey[key] = sorted
        cache.setProjectFiles(sorted, projectID: projectID, dirPath: dirPath)
    }

    private func replaceFileEntry(oldPath: String, with entry: ProjectFileEntry, projectID: String, dirPath: String) {
        let key = FilesKey(projectID: projectID, dirPath: dirPath)
        var entries = (filesByKey[key] ?? []).filter { $0.path != oldPath && $0.path != entry.path }
        entries.append(entry)
        let sorted = ProjectFileEntry.sorted(entries)
        filesByKey[key] = sorted
        cache.setProjectFiles(sorted, projectID: projectID, dirPath: dirPath)
    }
}
