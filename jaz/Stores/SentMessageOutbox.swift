import Foundation

/// What a send carries besides its words, kept so it can be sent again.
struct SendPayload {
    var attachments: [AttachmentUpload]
    var planRequested: Bool
    var route: TurnRoute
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
        var acknowledgement: AsyncStream<Void>.Continuation?

        mutating func accept() {
            turn.accept()
            acknowledgement?.finish()
            acknowledgement = nil
        }
    }

    private var entries: [String: [Entry]] = [:]
    /// The send each stored message came from, by thread and message
    /// sequence, so a chat can keep drawing the message as the row it sent.
    private(set) var identities: [String: [Int: UUID]] = [:]

    func represents(_ sendID: UUID, in sessionID: String) -> Bool {
        entry(sendID, in: sessionID)?.payload.route.isDirect == true ||
            identities[sessionID]?.values.contains(sendID) == true
    }

    func turns(in sessionID: String) -> [LiveTurn] {
        entries[sessionID]?.map(\.turn) ?? []
    }

    func turn(_ sendID: UUID, in sessionID: String) -> LiveTurn? {
        entry(sendID, in: sessionID)?.turn
    }

    mutating func add(_ turn: LiveTurn, payload: SendPayload) {
        entries[turn.sessionID, default: []].append(Entry(turn: turn, payload: payload))
    }

    /// The next POST waits for admission, which can arrive over either channel.
    mutating func beginAdmission(_ turn: LiveTurn, acknowledgement: AsyncStream<Void>.Continuation) -> SendPayload? {
        guard let index = index(of: turn.sendID, in: turn.sessionID),
              entries[turn.sessionID]?[index].turn.delivery == .sending else { return nil }
        entries[turn.sessionID]?[index].acknowledgement = acknowledgement
        return entries[turn.sessionID]?[index].payload
    }

    mutating func accept(_ turn: LiveTurn) {
        guard let index = index(of: turn.sendID, in: turn.sessionID) else { return }
        entries[turn.sessionID]?[index].accept()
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
        entry.acknowledgement = nil
        entry.turn.isShown = entry.payload.route.isDirect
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

    /// A lost acknowledgement can leave a retry bubble until the next
    /// history or queue snapshot confirms that the server took the send.
    @discardableResult
    mutating func settle(
        _ sessionID: String,
        against messages: [ChatMessage],
        deliveries: [OutboxEntry] = [],
        waiting: [QueuedMessage] = []
    ) -> Bool {
        guard let tracked = entries[sessionID] else { return false }
        let matches = SentMessageMatches(tracked.map(\.turn), in: messages, excluding: identities[sessionID] ?? [:])
        var remaining: [Entry] = []
        for var entry in tracked {
            let turn = entry.turn
            let copy = matches.copies[turn.sendID]
            entry.turn.beforeSequence = matches.before[turn.sendID]
            let delivery = deliveries.first { UUID(uuidString: $0.clientRequestID) == turn.sendID }
            let queued = waiting.contains(where: turn.matches)
            // A text-only match can adopt a finished send, but must never
            // unblock another POST while this one is still in flight.
            if copy?.clientMessageID != nil || queued || delivery != nil {
                entry.accept()
            }
            if !turn.ended {
                remaining.append(entry)
            } else if let copy {
                identities[sessionID, default: [:]][copy.seq] = turn.sendID
            } else if delivery?.error == nil && (entry.payload.route.isDirect || !queued) {
                remaining.append(entry)
            }
        }
        guard !remaining.elementsEqual(tracked, by: { $0.turn == $1.turn }) else { return false }
        entries[sessionID] = remaining.isEmpty ? nil : remaining
        return true
    }
}
