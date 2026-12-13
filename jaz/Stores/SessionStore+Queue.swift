import Foundation

extension SessionStore {
    func queuedMessages(for sessionID: String) -> [QueuedMessage] {
        QueuedMessage.normalized(queueSession(sessionID)?.queuedMessages)
    }

    /// Returns the server ID if this prompt is still waiting. A queued receipt
    /// remains authoritative when the follow-up read fails.
    @discardableResult
    func admitTurn(
        sessionID: String,
        request: SubmitTurn,
        repository: any SessionRepository,
        route: TurnRoute = .steer,
        onAccepted: () -> Void = {}
    ) async throws -> String? {
        let generation = queueGeneration
        guard queueIsCurrent(generation, repository: repository) else { throw CancellationError() }
        guard connection.canWriteWorkspace else { throw ConnectionStore.viewerReadOnlyError }
        let receipt: TurnSubmission
        do {
            receipt = try await repository.submitTurn(sessionID: sessionID, request: request, route: route)
        } catch {
            guard route != .bot, queueIsCurrent(generation, repository: repository),
                  let snapshot = try? await repository.loadQueue(id: sessionID),
                  queueIsCurrent(generation, repository: repository),
                  let waiting = snapshot.queue.first(where: { $0.clientRequestID == request.clientRequestID })
            else { throw error }
            updateQueue(sessionID) { $0.apply(snapshot) }
            onAccepted()
            return waiting.id
        }
        onAccepted()
        guard queueIsCurrent(generation, repository: repository) else { throw CancellationError() }
        guard route != .bot, receipt.queued else { return nil }
        let before = queueSession(sessionID)
        let refreshed = await refreshSession(id: sessionID)
        guard queueIsCurrent(generation, repository: repository) else { throw CancellationError() }
        if !refreshed, queueSession(sessionID) == before {
            let waiting = request.waitingPrompt(id: receipt.turn.id)
            updateQueue(sessionID) { session in
                if session.queuedMessages?.contains(where: { $0.id == waiting.id }) != true {
                    session.queuedMessages = (session.queuedMessages ?? []) + [waiting]
                }
            }
            return waiting.id
        }
        return queuedMessages(for: sessionID).first { $0.id == receipt.turn.id }?.id
    }

    func deleteQueuedPrompt(sessionID: String, id: String) async -> String? {
        await mutateQueue(sessionID: sessionID, mutation: .delete(id: id))
    }

    func editQueuedPrompt(sessionID: String, id: String, text: String) async -> String? {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty else {
            return nil
        }
        return await mutateQueue(sessionID: sessionID, mutation: .edit(id: id, text: trimmed))
    }

    func reorderQueuedPrompts(sessionID: String, ids: [String]) async -> String? {
        await mutateQueue(sessionID: sessionID, mutation: .reorder(ids: ids))
    }

    func steerQueuedPrompt(sessionID: String, id: String) async -> String? {
        let generation = queueGeneration
        let repository = connection.repository
        if let error = await mutateQueue(sessionID: sessionID, mutation: .steer(id: id)) {
            return error
        }
        // Without checkpointed live events the thread is read again to show
        // the prompt in its turn. A long thread takes seconds to read, so the
        // read waits until the queue is free for its next change.
        if !connection.supportsSSECheckpoint, let repository {
            await reloadSteeredThread(sessionID: sessionID, repository: repository, generation: generation)
        }
        return nil
    }

    private func mutateQueue(sessionID: String, mutation: QueueMutationRequest) async -> String? {
        guard connection.canWriteWorkspace else {
            return ConnectionStore.viewerReadOnlyMessage
        }
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        if !connection.supportsQueueControls {
            return "Queue controls are unavailable on this server."
        }
        let previous = queueMutations[sessionID]?.task
        let generation = queueGeneration
        let operationID = UUID()
        let task = Task<String?, Never> { @MainActor in
            _ = await previous?.value
            guard self.queueIsCurrent(generation, repository: repository) else {
                return nil
            }
            return await self.performQueueMutation(
                sessionID: sessionID,
                mutation: mutation,
                repository: repository,
                generation: generation
            )
        }
        queueMutations[sessionID] = (operationID, task)
        let result = await task.value
        if queueMutations[sessionID]?.id == operationID {
            queueMutations[sessionID] = nil
        }
        return result
    }

    private func performQueueMutation(
        sessionID: String,
        mutation: QueueMutationRequest,
        repository: any SessionRepository,
        generation: UUID
    ) async -> String? {
        let previous = queuedMessages(for: sessionID)
        let optimistic: [QueuedMessage]
        switch mutation.preview(in: previous) {
        case let .update(queue): optimistic = queue
        case let .invalid(message): return message
        case .unchanged: return nil
        }
        setQueuedMessages(optimistic, for: sessionID)
        let optimisticSession = queueSession(sessionID)
        do {
            let queue = try await repository.mutateQueue(sessionID: sessionID, mutation: mutation)
            guard queueIsCurrent(generation, repository: repository) else { return nil }
            if queueSession(sessionID) == optimisticSession {
                updateQueue(sessionID) { $0.apply(queue) }
            } else {
                await refreshSession(id: sessionID)
            }
        } catch {
            guard queueIsCurrent(generation, repository: repository) else { return nil }
            // The server may have saved a change whose response was lost, so
            // the thread shows the server's queue rather than a guess.
            let server = try? await repository.session(id: sessionID, refreshing: queueSession(sessionID))
            guard queueIsCurrent(generation, repository: repository) else { return nil }
            guard let server else {
                if queuedMessages(for: sessionID) == optimistic {
                    setQueuedMessages(previous, for: sessionID)
                }
                return error.localizedDescription
            }
            applyQueue(of: server)
            guard mutation.isApplied(in: QueuedMessage.normalized(server.queuedMessages)) else {
                return error.localizedDescription
            }
        }
        return nil
    }

    /// Shows a server snapshot's queue unless the thread shows a newer one.
    private func applyQueue(of snapshot: JazSession) {
        guard !showsNewerSnapshot(than: snapshot) else {
            return
        }
        updateQueue(snapshot.id) { session in
            session.copyQueue(from: snapshot)
            session.updatedAt = ISODate.later(session.updatedAt, snapshot.updatedAt)
        }
    }

    private func queueIsCurrent(_ generation: UUID, repository: any SessionRepository) -> Bool {
        generation == queueGeneration && !Task.isCancelled && connection.repository === repository
    }

    /// Reloads the thread to show a steered prompt in its turn, unless live
    /// events changed the thread meanwhile.
    private func reloadSteeredThread(sessionID: String, repository: any SessionRepository, generation: UUID) async {
        guard queueIsCurrent(generation, repository: repository) else { return }
        let revision = detailRevisions[sessionID]
        let reactionRevision = messageReactions.revision
        let previous = queueSession(sessionID)
        do {
            let payload = try await repository.sessionMessages(id: sessionID)
            guard queueIsCurrent(generation, repository: repository),
                  queueSession(sessionID) == previous,
                  detailRevisions[sessionID] == revision
            else {
                return
            }
            var detail = ThreadDetail(payload: payload)
            if let existing = details[sessionID] {
                detail.preserveHistory(from: existing)
            }
            messageReactions.acceptSnapshot(payload, through: reactionRevision)
            setDetail(detail, for: sessionID)
            upsertSession(payload.session)
        } catch {
            // The live stream brings the steered prompt when this cannot.
        }
    }

    private func setQueuedMessages(_ messages: [QueuedMessage], for sessionID: String) {
        updateQueue(sessionID) { $0.queuedMessages = messages }
    }
}
