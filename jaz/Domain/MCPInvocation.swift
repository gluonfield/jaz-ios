import Foundation

nonisolated struct MCPInvocation: Codable, Hashable, Sendable {
    var serverID: String
    var tool: String
    var invocationID: String?
    var pluginID: String?
    var pluginName: String?
    var title: String?
    var icon: String?

    enum CodingKeys: String, CodingKey {
        case serverID = "server_id"
        case tool
        case invocationID = "invocation_id"
        case pluginID = "plugin_id"
        case pluginName = "plugin_name"
        case title
        case icon
    }

    var displayTitle: String {
        let action: String
        if let title, !title.isEmpty, title != tool {
            action = title
        } else {
            let words = tool.split(whereSeparator: { $0 == "_" || $0 == "-" }).joined(separator: " ")
                .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            action = words.prefix(1).uppercased() + words.dropFirst()
        }
        guard let pluginName, !pluginName.isEmpty else { return action }
        if action.isEmpty { return pluginName }
        if action.localizedCaseInsensitiveContains(pluginName) { return action }
        return "\(pluginName) \(action)"
    }
}

extension ACPToolCall {
    nonisolated var pluginCall: MCPInvocation? {
        if let mcp { return mcp }
        guard let input = rawInput?.object ?? rawInput?.string.flatMap({ JSONValue(text: $0)?.object }),
              let server = input["server"]?.string, let name = input["tool"]?.string,
              input["arguments"] != nil, server == "jaz_mcp" || title == "\(server): \(name)" else { return nil }
        if server == "jaz_mcp", name.hasPrefix("mcp_") {
            let parts = name.dropFirst(4).components(separatedBy: "_main_")
            return MCPInvocation(serverID: parts.first ?? name, tool: parts.last ?? name)
        }
        return MCPInvocation(serverID: server, tool: name)
    }

    nonisolated static func groupedByPlugin(_ calls: [ACPToolCall]) -> [[ACPToolCall]] {
        var groups: [[ACPToolCall]] = []
        for call in calls {
            if !groups.isEmpty, groups.last?.first?.pluginCall?.serverID == call.pluginCall?.serverID {
                groups[groups.count - 1].append(call)
            } else {
                groups.append([call])
            }
        }
        return groups
    }
}

nonisolated struct MCPAppEvent: Codable, Hashable, Sendable {
    var serverID: String
    var tool: String
    var mcp: MCPInvocation?
    var presented: Bool?
    var arguments: JSONValue?
    var result: JSONValue

    enum CodingKeys: String, CodingKey {
        case serverID = "server_id"
        case tool, mcp, presented, arguments, result
    }

    var entry: MCPEntrypoint {
        let identity = mcp ?? MCPInvocation(serverID: serverID, tool: tool)
        return MCPEntrypoint(serverID: serverID, tool: tool, type: "inline", title: identity.displayTitle, icon: identity.icon)
    }

    var fallbackText: String? {
        let text = result.object?["content"]?.array?.compactMap { $0.object?["text"]?.string }.joined(separator: "\n\n")
        if let text, !text.isEmpty { return text }
        return result.object?["structuredContent"]?.text
    }
}

extension SessionEvent {
    nonisolated var liveMCPAppID: String? {
        guard durableSequence == nil, let id = presentedMCPApp?.mcp?.invocationID, !id.isEmpty else { return nil }
        return "\(sessionID):mcp:\(at):\(id)"
    }

    nonisolated var presentedMCPApp: MCPAppEvent? {
        guard type == "mcp_app", mcpApp?.presented == true else { return nil }
        return mcpApp
    }
}
