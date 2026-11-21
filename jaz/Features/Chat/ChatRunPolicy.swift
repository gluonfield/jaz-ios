import Foundation

struct ChatRunPolicy: Equatable {
    enum MessageDisposition: Equatable {
        case send
        case queue
    }

    var showsCurrentWork: Bool
    var messageDisposition: MessageDisposition

    var allowsErrorRecovery: Bool {
        messageDisposition == .send
    }

    /// The thread holds a turn as far as its record and this client know,
    /// however long it has been quiet: desktop's `sessionRunning`, which
    /// shows its live status, red once the run looks stuck.
    var running: Bool {
        messageDisposition == .queue
    }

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
        let disposition: MessageDisposition = locallyActive || status == "running" || (acpClaimsRunning && status != "interrupted")
            ? .queue
            : .send

        return ChatRunPolicy(
            showsCurrentWork: showsCurrentWork,
            messageDisposition: disposition
        )
    }
}

/// Desktop's running turn (`Transcript`'s `working` turn): a thread marked
/// running keeps its last turn unfolded, however long it has been quiet,
/// and draws only that turn's trailing row live (`activityActive`), so one
/// thought reads "Thinking" and one tool run spins.
struct RunningTurn: Equatable {
    var id: String
    /// The turn's trailing row, drawn live.
    var liveRowID: String?

    init?(turns: [TimelineTurn], policy: ChatRunPolicy) {
        guard policy.running, let turn = turns.last else {
            return nil
        }
        id = turn.id
        liveRowID = turn.items.last?.id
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
                streams.liveTurn(for: sessionID).map { $0.error == nil } ?? false,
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
