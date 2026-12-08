import Foundation

enum SessionRunSignal: Hashable, Sendable {
    case idle
    /// Heard from recently enough to count as work under way.
    case live
    /// Silent for long enough to look stuck, for this long when known.
    case stale(TimeInterval?)

    var isStale: Bool {
        if case .stale = self { return true }
        return false
    }

    var countsAsCurrentWork: Bool {
        self == .live
    }
}

@MainActor
enum SessionLiveness {
    private static let staleInterval: TimeInterval = 120

    static func signal(running: Bool, updatedAt: String, lastActivityAt: String?, now: Date = .now) -> SessionRunSignal {
        signal(
            running: running,
            updatedAtDate: ISODate.parse(updatedAt),
            lastActivityDate: lastActivityAt.flatMap(ISODate.parse),
            now: now
        )
    }

    static func signal(running: Bool, updatedAtDate: Date?, lastActivityDate: Date?, now: Date = .now) -> SessionRunSignal {
        guard running else { return .idle }
        guard let activity = latestEventTime(updatedAtDate, lastActivityDate) else {
            // Running is claimed but there is no activity timestamp at all (e.g. a
            // trimmed mobile payload drops `activity`, or a stale/orphaned ACP
            // `acpState: running` on an otherwise-idle thread). With zero evidence
            // of *when*, this is not credible current work — classify it as stale
            // so it doesn't count as live and render a confident "working" spinner.
            return .stale(nil)
        }
        let age = max(0, now.timeIntervalSince(activity))
        return age <= staleInterval ? .live : .stale(age)
    }

    static func latestEventTime(_ first: String?, _ second: String?) -> Date? {
        latestEventTime(first.flatMap(ISODate.parse), second.flatMap(ISODate.parse))
    }

    static func latestEventTime(_ first: Date?, _ second: Date?) -> Date? {
        let left = first
        let right = second
        switch (left, right) {
        case let (.some(left), .some(right)):
            return max(left, right)
        case let (.some(left), .none):
            return left
        case let (.none, .some(right)):
            return right
        case (.none, .none):
            return nil
        }
    }

    /// What a run that looks stuck says beside its status: how long it has
    /// been silent. A run heard from recently, or one whose provider is
    /// retrying, shows its status alone.
    static func detailText(for signal: SessionRunSignal, retrying: Bool) -> String {
        guard !retrying, case let .stale(age) = signal else { return "" }
        return age.map { "no updates for \(ElapsedTime.compact($0))" } ?? "no recent updates"
    }

    /// Desktop's status for a running thread, before any provider retry
    /// status, which replaces it.
    static func label(agent: String?, compacting: Bool, stale: Bool, starting: Bool, thinking: Bool) -> String {
        if compacting {
            return stale ? "Compaction is still marked running" : "Compacting"
        }
        if stale {
            return "\(AgentLabel.name(agent)) is still marked running"
        }
        if starting {
            return "Starting \(AgentLabel.name(agent))"
        }
        return thinking ? "Thinking" : "Working"
    }
}

extension JazSession {
    /// Running, by a signal recent enough to count as work under way.
    @MainActor
    var isFreshlyRunning: Bool {
        guard status.trimmed.lowercased() == "running" else { return false }
        let signal = SessionLiveness.signal(running: true, updatedAt: updatedAt, lastActivityAt: lastAttentionAt)
        return signal.countsAsCurrentWork
    }
}
