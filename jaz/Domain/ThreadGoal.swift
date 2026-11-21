import Foundation

/// A goal the thread's agent keeps working towards across turns, as the
/// backend reports it on the thread and in `goal_update` events.
nonisolated struct ThreadGoal: Codable, Hashable, Sendable {
    var objective: String?
    var status: String?
    var tokenBudget: Int64?
    var tokensUsed: Int64?

    enum CodingKeys: String, CodingKey {
        case objective
        case status
        case tokenBudget = "token_budget"
        case tokensUsed = "tokens_used"
    }

    /// Desktop shows a goal until it is complete.
    var isActive: Bool {
        guard let status, !status.isEmpty else { return false }
        return status != "complete"
    }

    /// Desktop's words for the goal's status, ahead of its objective.
    var statusLabel: String {
        switch status {
        case "requested":
            return "Goal requested"
        case "active":
            return "Goal"
        case "complete":
            return "Goal complete"
        case "blocked":
            return "Goal blocked"
        case "budgetLimited":
            return "Goal auto-continue limit reached"
        case "usageLimited":
            return "Goal usage limited"
        case let status? where !status.isEmpty:
            return "Goal \(status)"
        default:
            return "Goal"
        }
    }

    /// Tokens used against the automatic-continuation limit, when there is one.
    var tokenProgress: (used: Int64, budget: Int64, fraction: Double)? {
        guard let tokenBudget else { return nil }
        let used = max(0, tokensUsed ?? 0)
        let budget = max(0, tokenBudget)
        if budget == 0 {
            return (used, budget, used > 0 ? 1 : 0)
        }
        return (used, budget, min(1, Double(used) / Double(budget)))
    }
}

/// A goal event in a thread: the goal it set, or the goal cleared.
nonisolated enum TimelineGoal: Hashable, Sendable {
    case set(ThreadGoal)
    case cleared

    init?(_ event: SessionEvent) {
        switch event.type {
        case "goal_update":
            guard let goal = event.goal else { return nil }
            self = .set(goal)
        case "goal_clear":
            self = .cleared
        default:
            return nil
        }
    }
}

extension TimelineBuild {
    /// The goal desktop shows above the composer: the latest goal event's,
    /// else the one the thread records, until it is complete.
    func activeGoal(recorded: ThreadGoal?) -> ThreadGoal? {
        let goal: ThreadGoal?
        switch latestGoal {
        case let .set(latest):
            goal = latest
        case .cleared:
            goal = nil
        case nil:
            goal = recorded
        }
        return goal?.isActive == true ? goal : nil
    }
}
