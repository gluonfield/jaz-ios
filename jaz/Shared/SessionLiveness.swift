import Foundation

enum SessionRunSignal: Hashable, Sendable {
    case idle
    case live(TimeInterval)
    case quiet(TimeInterval?)
    case stale(TimeInterval?)

    var isStale: Bool {
        if case .stale = self { return true }
        return false
    }

    var countsAsCurrentWork: Bool {
        switch self {
        case .live, .quiet:
            return true
        case .idle, .stale:
            return false
        }
    }

    var age: TimeInterval? {
        switch self {
        case .idle:
            return nil
        case let .live(age):
            return age
        case let .quiet(age):
            return age
        case let .stale(age):
            return age
        }
    }
}

@MainActor
enum SessionLiveness {
    private static let liveInterval: TimeInterval = 30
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
        if age <= liveInterval { return .live(age) }
        if age <= staleInterval { return .quiet(age) }
        return .stale(age)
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

    /// Desktop's words beside the status: how recently the run was heard from.
    static func detailText(for signal: SessionRunSignal, retrying: Bool) -> String {
        let age = signal.age.map(ElapsedTime.compact) ?? ""
        if retrying {
            return age.isEmpty ? "" : "- \(age) ago"
        }
        switch signal {
        case .idle:
            return ""
        case .live:
            return age.isEmpty ? "- live" : "- live \(age) ago"
        case .quiet:
            return age.isEmpty ? "- quiet" : "- quiet for \(age)"
        case .stale:
            return age.isEmpty ? "no recent updates" : "no updates for \(age)"
        }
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
