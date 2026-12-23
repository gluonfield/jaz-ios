import Foundation

enum SessionRunSignal: Hashable, Sendable {
    case idle
    /// Heard from recently enough to count as work under way.
    case live
    /// Silent for long enough to look stuck, for this long when known.
    case stale(TimeInterval?)

    var countsAsCurrentWork: Bool {
        self == .live
    }
}

@MainActor
struct SessionLiveness {
    enum Status: Equatable {
        case work(String)
        case system(String)
        case alert(String, detail: String)

        var label: String {
            switch self {
            case let .work(label), let .system(label), let .alert(label, _): label
            }
        }

        var alertDetail: String? {
            if case let .alert(_, detail) = self { return detail }
            return nil
        }
    }

    var agent: String?
    var starting = false
    var thinking = false
    var compacting = false
    var retrying: String?
    var updatedAtDate: Date?
    var lastActivityDate: Date?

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

    func status(at now: Date) -> Status {
        if let retrying { return .alert(retrying, detail: "") }
        let signal = Self.signal(
            running: true, updatedAtDate: updatedAtDate, lastActivityDate: lastActivityDate, now: now
        )
        if case let .stale(age) = signal {
            let label = compacting ? "Compaction is still marked running" : "\(AgentLabel.name(agent)) is still marked running"
            let detail = age.map { "no updates for \(ElapsedTime.compact($0))" } ?? "no recent updates"
            return .alert(label, detail: detail)
        }
        if compacting { return .system("Compacting") }
        if starting { return .system("Starting \(AgentLabel.name(agent))") }
        return .work(thinking ? "Thinking" : "Working")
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
