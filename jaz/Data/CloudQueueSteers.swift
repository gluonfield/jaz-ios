/// Queued turns Jaz Cloud accepted a steer for, by thread. Local moves a
/// steered prompt out of its queue at once, as the thread's pending steer;
/// Cloud lists the queued turn until the running turn takes it. Meanwhile
/// the turn is shown the Local way.
struct CloudQueueSteers {
    /// Queued turn IDs by thread, oldest steer first.
    private var waiting: [String: [String]] = [:]

    mutating func accept(_ id: String, in threadID: String) {
        guard waiting[threadID]?.contains(id) != true else { return }
        waiting[threadID, default: []].append(id)
    }

    /// The queue as Local shows it, and the steer still waiting for the
    /// running turn. A turn the queue no longer lists was taken; once the
    /// thread stops, a steer it did not take is an ordinary queued turn again.
    mutating func present(
        _ queue: [QueuedMessage],
        in threadID: String,
        running: Bool
    ) -> (queue: [QueuedMessage], steer: QueuedMessage?) {
        let listed = Set(queue.compactMap(\.id))
        let steered = running ? (waiting[threadID] ?? []).filter(listed.contains) : []
        waiting[threadID] = steered.isEmpty ? nil : steered
        let steer = steered.first.flatMap { first in queue.first { $0.id == first } }
        return (queue.filter { prompt in !steered.contains { $0 == prompt.id } }, steer)
    }

    /// `mutation` as Cloud takes it. Cloud reorders every turn it lists, so a
    /// reorder of the queue shown puts the steered turns first, as the
    /// running turn takes them next.
    func request(for mutation: QueueMutationRequest, in threadID: String) -> QueueMutationRequest {
        guard case let .reorder(ids) = mutation, let steered = waiting[threadID] else { return mutation }
        return .reorder(ids: steered + ids.filter { !steered.contains($0) })
    }
}
