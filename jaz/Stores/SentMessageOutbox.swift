import Foundation

/// What a send carries besides its words, kept so it can be sent again.
struct SendPayload {
    enum Route: Equatable {
        /// Starts a turn, or joins the one a bot is running.
        case stream
        /// Waits in the queue of a thread that is running a turn; `now`
        /// delivers it into that turn.
        case queue(now: Bool)
    }

    var attachments: [AttachmentUpload]
    var planRequested: Bool
    var voice: Bool
    var route: Route
    /// The files as the server holds them, once they have arrived; a send
    /// tried again does not upload them twice.
    var uploaded: [Attachment]?
}

/// Each thread's messages sent from this device that its stored messages do
/// not hold yet, oldest first. A message leaves only when its request is
/// over and its stored copy has loaded, or when the person deletes it;
/// nothing else takes it off screen.
struct SentMessageOutbox {
    private struct Entry {
        var turn: LiveTurn
        var payload: SendPayload
    }

    private var entries: [String: [Entry]] = [:]
    /// The send each stored message came from, by thread and message
    /// sequence, so a chat can keep drawing the message as the row it sent.
    private(set) var identities: [String: [Int: UUID]] = [:]

    func turns(in sessionID: String) -> [LiveTurn] {
        entries[sessionID]?.map(\.turn) ?? []
    }

    func turn(_ sendID: UUID, in sessionID: String) -> LiveTurn? {
        entry(sendID, in: sessionID)?.turn
    }

    func payload(_ sendID: UUID, in sessionID: String) -> SendPayload? {
        entry(sendID, in: sessionID)?.payload
    }

    mutating func add(_ turn: LiveTurn, payload: SendPayload) {
        entries[turn.sessionID, default: []].append(Entry(turn: turn, payload: payload))
    }

    /// Changes a send that is still here. False for one that has left, which
    /// stays gone.
    @discardableResult
    mutating func update(_ sendID: UUID, in sessionID: String, _ change: (inout LiveTurn) -> Void) -> Bool {
        guard var tracked = entries[sessionID], let index = index(of: sendID, in: sessionID) else { return false }
        change(&tracked[index].turn)
        entries[sessionID] = tracked
        return true
    }

    mutating func setUploaded(_ uploaded: [Attachment], for sendID: UUID, in sessionID: String) {
        guard let index = index(of: sendID, in: sessionID) else { return }
        entries[sessionID]?[index].payload.uploaded = uploaded
    }

    /// Readies a message the server never took to go again, at the end of
    /// its chat, where one sent now would go.
    mutating func restart(_ sendID: UUID, in sessionID: String) -> (turn: LiveTurn, payload: SendPayload)? {
        guard let index = index(of: sendID, in: sessionID),
              var entry = entries[sessionID]?[index],
              case .failed = entry.turn.delivery
        else { return nil }
        entry.turn.restart()
        entries[sessionID]?.remove(at: index)
        entries[sessionID]?.append(entry)
        return (entry.turn, entry.payload)
    }

    mutating func remove(_ sendID: UUID, in sessionID: String) {
        entries[sessionID]?.removeAll { $0.turn.sendID == sendID }
        if entries[sessionID]?.isEmpty == true {
            entries[sessionID] = nil
        }
    }

    private func index(of sendID: UUID, in sessionID: String) -> Int? {
        entries[sessionID]?.firstIndex { $0.turn.sendID == sendID }
    }

    private func entry(_ sendID: UUID, in sessionID: String) -> Entry? {
        entries[sessionID]?.first { $0.turn.sendID == sendID }
    }

    /// Lets go of each send whose request is over and whose copy `messages`,
    /// the thread's stored ones, now hold. The stored message is on screen
    /// in its place by then, so nothing is ever between the two. True when
    /// any send left.
    mutating func settle(_ sessionID: String, against messages: [ChatMessage]) -> Bool {
        guard let tracked = entries[sessionID] else { return false }
        let copies = tracked.map(\.turn).storedCopies(in: messages)
        var remaining: [Entry] = []
        var settledThrough = 0
        for entry in tracked {
            guard entry.turn.ended, let index = copies[entry.turn.sendID] else {
                remaining.append(entry)
                continue
            }
            let sequence = messages[index].seq
            identities[sessionID, default: [:]][sequence] = entry.turn.sendID
            settledThrough = max(settledThrough, sequence)
        }
        guard remaining.count != tracked.count else { return false }
        // A copy now spoken for cannot also be a later send's of the same words.
        for index in remaining.indices where copies[remaining[index].turn.sendID] == nil {
            remaining[index].turn.persistedThroughSequence = max(remaining[index].turn.persistedThroughSequence, settledThrough)
        }
        entries[sessionID] = remaining.isEmpty ? nil : remaining
        return true
    }
}
