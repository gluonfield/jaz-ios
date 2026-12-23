import Foundation

struct ChatRunPolicy: Equatable {
    var showsCurrentWork: Bool
    var running: Bool

    var allowsErrorRecovery: Bool { !running }

    static func resolve(
        locallyActive: Bool,
        sessionStatus: String?,
        isACP: Bool,
        acpState: String?,
        updatedAt: Date?,
        lastActivityAt: Date?
    ) -> ChatRunPolicy {
        let status = sessionStatus?.trimmed.lowercased() ?? ""
        let state = acpState?.trimmed.lowercased() ?? ""
        let acpClaimsRunning = isACP && (state == "running" || state == "starting")

        let remotePresentationClaim: Bool
        switch status {
        case "running":
            remotePresentationClaim = true
        case "idle", "error", "interrupted":
            remotePresentationClaim = false
        default:
            remotePresentationClaim = acpClaimsRunning
        }

        let remoteSignal = SessionLiveness.signal(
            running: remotePresentationClaim,
            updatedAtDate: updatedAt,
            lastActivityDate: lastActivityAt
        )
        let showsCurrentWork = locallyActive || remoteSignal.countsAsCurrentWork
        let running = locallyActive || status == "running" || (acpClaimsRunning && status != "interrupted")
        return ChatRunPolicy(showsCurrentWork: showsCurrentWork, running: running)
    }
}

/// The last turn stays live while the thread is running, even when quiet.
/// Inline rows stream at the tail. Folded work tracks parallel tools.
struct RunningTurn {
    let id: String
    let liveRowID: String?
    let sections: [TurnSection]
    let activity: LiveActivity?

    init?(last: TimelineTurn?, policy: ChatRunPolicy) {
        guard policy.running, let turn = last else { return nil }
        id = turn.id
        liveRowID = turn.items.last?.id
        (sections, activity) = TranscriptTurnSections.liveTurn(for: turn)
    }
}

extension ChatRunPolicy {
    /// A thread's policy as this client sees it: the stored status and
    /// timestamps plus this client's own send and live events. A send that
    /// failed is over, as on desktop: its turn stays only to show the error.
    static func current(
        sessionID: String,
        session: JazSession?,
        detail: ThreadDetail?,
        streams: StreamCoordinator
    ) -> ChatRunPolicy {
        resolve(
            locallyActive: streams.isStreaming(sessionID: sessionID) ||
                streams.isCancelling(sessionID: sessionID) ||
                streams.liveTurn(for: sessionID)?.isWorking ?? false,
            sessionStatus: session?.status,
            isACP: session?.isACP == true,
            acpState: detail?.acpState,
            updatedAt: (detail?.sessionUpdated ?? session.flatMap { ParsedTimestamp(raw: $0.updatedAt) })?.date,
            lastActivityAt: lastActivity(sessionID: sessionID, detail: detail, streams: streams)?.date
        )
    }

    /// The thread's latest sign of life: stored activity, live events and a send in flight.
    static func lastActivity(sessionID: String, detail: ThreadDetail?, streams: StreamCoordinator) -> ParsedTimestamp? {
        var latest = detail?.latestActivity
        latest = ParsedTimestamp.latest(latest, streams.latestEventActivity(for: sessionID))
        if let liveTurn = streams.liveTurn(for: sessionID) {
            latest = ParsedTimestamp.latest(
                latest,
                ParsedTimestamp(raw: ISODate.format(liveTurn.at), date: liveTurn.at)
            )
        }
        return latest
    }
}
