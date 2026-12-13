import Foundation

extension SessionEventLogic {
    /// Project a delivered app at its call. Older events have no correlation
    /// ID, so leave them where they arrived, even for identical queries.
    nonisolated static func placingMCPApps(_ events: [SessionEvent], messages: [ChatMessage]) -> [SessionEvent] {
        guard events.contains(where: { $0.presentedMCPApp?.mcp?.invocationID != nil }) else { return events }
        let starts = messages.filter { $0.role == "user" }.compactMap { ISODate.parse($0.createdAt) }
        struct Key: Hashable {
            let sessionID: String
            let serverID: String
            let tool: String
            let invocationID: String
            let turn: Int?
        }

        func keyFor(_ event: SessionEvent, _ identity: MCPInvocation?) -> Key? {
            guard let identity, let id = identity.invocationID, !id.isEmpty else { return nil }
            let at = ISODate.parse(event.at) ?? .distantPast
            return Key(sessionID: event.sessionID, serverID: identity.serverID, tool: identity.tool,
                       invocationID: id, turn: starts.lastIndex { $0 <= at })
        }

        func appKey(_ event: SessionEvent) -> Key? {
            guard let app = event.presentedMCPApp, let key = keyFor(event, app.mcp),
                  key.serverID == app.serverID, key.tool == app.tool else { return nil }
            return key
        }

        func toolCalls(_ event: SessionEvent) -> [ACPToolCall] {
            guard event.type == "acp_tool" || event.type == "acp" else { return [] }
            return event.acp?.toolCalls ?? []
        }

        var apps: [Key: SessionEvent] = [:]
        var matched = Set<Key>()
        for event in events {
            if let key = appKey(event) { apps[key] = event }
            for call in toolCalls(event) {
                if let key = keyFor(event, call.mcp) { matched.insert(key) }
            }
        }
        matched.formIntersection(apps.keys)
        guard !matched.isEmpty else { return events }

        var output: [SessionEvent] = []
        for var event in events {
            if let key = appKey(event), matched.contains(key) { continue }
            let calls = toolCalls(event)
            guard !calls.isEmpty else {
                output.append(event)
                continue
            }
            var remaining: [ACPToolCall] = []
            for call in calls {
                guard let key = keyFor(event, call.mcp), matched.contains(key) else {
                    remaining.append(call)
                    continue
                }
                if !remaining.isEmpty && event.type == "acp_tool" {
                    event.acp?.toolCalls = remaining
                    output.append(event)
                    remaining = []
                }
                if var app = apps.removeValue(forKey: key) {
                    app.at = event.at
                    var position = output.endIndex
                    // Old coalesced snapshots retain only a tool's completion
                    // sequence. Its start can still restore the invocation slot.
                    if calls.count == 1, let raw = call.startedAt, let start = ISODate.parse(raw),
                       let end = ISODate.parse(event.at), start < end,
                       starts.lastIndex(where: { $0 <= start }) == key.turn {
                        app.at = raw
                        while event.firstSeq == nil, position > 0,
                              let previous = ISODate.parse(output[position - 1].at), previous > start {
                            position -= 1
                        }
                    }
                    output.insert(app, at: position)
                }
            }
            if !remaining.isEmpty || event.type == "acp" {
                event.acp?.toolCalls = remaining
                output.append(event)
            }
        }
        return output
    }
}
