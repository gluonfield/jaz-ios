import Foundation

/// Project Overview state management, SQLite WAL hydration, live SSE subscription,
/// coordinator bot binding, pause toggle, and project routine actions.
extension ProjectStore {
    private static let overviewReconnectInitialDelay: TimeInterval = 1.0
    private static let overviewReconnectMaxDelay: TimeInterval = 15.0

    func overview(for projectID: String) -> ProjectOverview? {
        overviewsByID[projectID]
    }

    func isOverviewUnsupported(for projectID: String) -> Bool {
        overviewUnsupportedProjectIDs.contains(projectID) || !supportsCanonicalProjects
    }

    func isOverviewLiveConnected(for projectID: String) -> Bool {
        overviewSSEConnectedProjectIDs.contains(projectID)
    }

    @discardableResult
    func hydrateOverview(projectID: String) -> ProjectOverview? {
        if let existing = overviewsByID[projectID] {
            return existing
        }
        if let cached = cache.projectOverview(for: projectID) {
            overviewsByID[projectID] = cached
            return cached
        }
        return nil
    }

    /// Loads `GET /v1/spaces/{id}/overview`, falling back cleanly on older servers
    /// (404 / 405 / 501) without surfacing spurious errors.
    @discardableResult
    func loadOverview(projectID: String) async -> ProjectOverview? {
        _ = hydrateOverview(projectID: projectID)
        guard supportsCanonicalProjects, let repo = connection.repository else {
            return overviewsByID[projectID]
        }
        let startEpoch = mutationEpoch
        let startScopeKey = connection.cacheScopeKey
        loadingOverviews.insert(projectID)
        overviewErrors[projectID] = nil
        defer { loadingOverviews.remove(projectID) }
        do {
            guard let loaded = try await repo.projectsAPI.overview(projectID: projectID) else {
                guard connection.repository === repo, connection.cacheScopeKey == startScopeKey else { return nil }
                overviewUnsupportedProjectIDs.insert(projectID)
                return nil
            }
            guard connection.repository === repo,
                  connection.cacheScopeKey == startScopeKey,
                  mutationEpoch == startEpoch
            else {
                return overviewsByID[projectID]
            }
            overviewUnsupportedProjectIDs.remove(projectID)
            storeOverview(loaded, for: projectID)
            return loaded
        } catch {
            guard connection.repository === repo, connection.cacheScopeKey == startScopeKey else { return nil }
            overviewErrors[projectID] = error.localizedDescription
            return overviewsByID[projectID]
        }
    }

    /// Streams live `GET /v1/spaces/{id}/overview/events` updates while a project
    /// detail screen is visible. Automatically cancels on task cancellation, scope
    /// change, access revocation, or older-server 404/405/501 fallback.
    func observeOverview(projectID: String) async {
        _ = hydrateOverview(projectID: projectID)
        guard supportsCanonicalProjects, !overviewUnsupportedProjectIDs.contains(projectID) else {
            return
        }
        guard let repo = connection.repository else {
            return
        }
        let startScopeKey = connection.cacheScopeKey
        var reconnectDelay = Self.overviewReconnectInitialDelay
        defer {
            overviewSSEConnectedProjectIDs.remove(projectID)
        }

        while !Task.isCancelled {
            guard connection.repository === repo,
                  connection.cacheScopeKey == startScopeKey,
                  supportsCanonicalProjects
            else {
                return
            }
            var shouldStop = false
            do {
                for try await event in repo.projectsAPI.streamOverviewEvents(projectID: projectID) {
                    guard !Task.isCancelled,
                          connection.repository === repo,
                          connection.cacheScopeKey == startScopeKey
                    else {
                        return
                    }
                    overviewSSEConnectedProjectIDs.insert(projectID)
                    overviewUnsupportedProjectIDs.remove(projectID)
                    overviewErrors[projectID] = nil
                    reconnectDelay = Self.overviewReconnectInitialDelay
                    if case .closed = event {
                        shouldStop = true
                        break
                    }
                    applyOverviewEvent(event, for: projectID)
                }
            } catch {
                if Task.isCancelled {
                    return
                }
                if ProjectsAPI.isMissingOverviewRoute(error) {
                    overviewUnsupportedProjectIDs.insert(projectID)
                    return
                }
                if case let APIError.http(status, _) = error, status == 401 || status == 403 {
                    overviewErrors[projectID] = error.localizedDescription
                    return
                }
            }
            overviewSSEConnectedProjectIDs.remove(projectID)
            if shouldStop || Task.isCancelled {
                return
            }
            do {
                try await Task.sleep(for: .seconds(reconnectDelay))
            } catch {
                return
            }
            reconnectDelay = min(Self.overviewReconnectMaxDelay, reconnectDelay * 2)
        }
    }

    func applyOverviewEvent(_ event: ProjectOverviewSSEEvent, for projectID: String) {
        switch event {
        case let .snapshot(snapshot):
            storeOverview(snapshot, for: projectID)
        case .closed:
            break
        default:
            guard let current = overviewsByID[projectID] else {
                return
            }
            let updated = current.applying(event)
            if updated != current {
                storeOverview(updated, for: projectID)
            }
        }
    }

    // MARK: - Coordinator Bot Binding, Pause Toggle & Routines

    @discardableResult
    func setPaused(id: String, paused: Bool) async throws -> JazProject {
        let updated = try await updateProject(id: id, patch: ProjectPatchRequest(paused: paused))
        if !isOverviewUnsupported(for: id) && !isOverviewLiveConnected(for: id) {
            _ = await loadOverview(projectID: id)
        }
        return updated
    }

    @discardableResult
    func setCoordinatorBot(id: String, botID: String?) async throws -> JazProject {
        let normalized = botID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let updated = try await updateProject(id: id, patch: ProjectPatchRequest(coordinatorBotID: normalized))
        if normalized.isEmpty, var existing = overviewsByID[id] {
            existing.coordinator = nil
            existing.project = updated
            overviewsByID[id] = existing
            cache.setProjectOverview(existing, for: id)
        }
        if !isOverviewUnsupported(for: id) {
            _ = await loadOverview(projectID: id)
        }
        return updated
    }

    func runProjectRoutine(id routineID: String, projectID: String) async throws {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: projectID), !existing.canContribute {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        try await repo.runRoutine(id: routineID)
        if !isOverviewLiveConnected(for: projectID) {
            _ = await loadOverview(projectID: projectID)
        }
    }

    func setProjectRoutineStatus(id routineID: String, paused: Bool, projectID: String) async throws {
        guard connection.canWriteWorkspace else {
            throw ConnectionStore.viewerReadOnlyError
        }
        if let existing = project(for: projectID), !existing.canManage {
            throw ConnectionStore.viewerReadOnlyError
        }
        guard let repo = connection.repository else {
            throw APIError.missingRepository
        }
        try await repo.setRoutineStatus(id: routineID, status: paused ? "paused" : "active")
        if !isOverviewLiveConnected(for: projectID) {
            _ = await loadOverview(projectID: projectID)
        }
    }

    // MARK: - Internal Storage Helper

    private func storeOverview(_ overview: ProjectOverview, for projectID: String) {
        overviewsByID[projectID] = overview
        cache.setProjectOverview(overview, for: projectID)
        if detailsByID[projectID] != overview.project {
            applyProjectRecord(overview.project)
        }
    }
}
