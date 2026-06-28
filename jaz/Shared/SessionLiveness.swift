import Foundation

enum SessionRunSignal: Hashable, Sendable {
    case idle
    case live(TimeInterval)
    case quiet(TimeInterval?)
    case stale(TimeInterval?)

    var isVisible: Bool {
        if case .idle = self { return false }
        return true
    }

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

    static func detailText(for signal: SessionRunSignal) -> String {
        let age = signal.age.map(formatDuration) ?? ""
        switch signal {
        case .idle:
            return ""
        case .live:
            return age.isEmpty ? "live" : "live, \(age) ago"
        case .quiet:
            return age.isEmpty ? "quiet" : "quiet for \(age)"
        case .stale:
            return age.isEmpty ? "no recent updates" : "no updates for \(age)"
        }
    }

    private static func formatDuration(_ interval: TimeInterval) -> String {
        let seconds = max(1, Int(interval))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }
}
