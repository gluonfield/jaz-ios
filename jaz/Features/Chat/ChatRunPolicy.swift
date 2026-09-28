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
