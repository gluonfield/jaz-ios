import Foundation

enum JazDeepLink: Hashable, Sendable {
    case newChat(projectPath: String?)
    case session(id: String, messageSeq: Int?)
    case allThreads
    case app(serverID: String, tool: String)

    static func parse(_ url: URL) -> JazDeepLink? {
        guard url.scheme?.lowercased() == "jaz",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        let host = components.host?.lowercased() ?? ""
        let pathParts = components.path
            .split(separator: "/")
            .map(String.init)

        if host == "new" || pathParts.first == "new" {
            let project = components.queryItems?
                .first { $0.name == "project" }?
                .value?
                .trimmed
            return .newChat(projectPath: project?.isEmpty == false ? project : nil)
        }

        if host == "sessions" || host == "threads" {
            guard let sessionID = pathParts.first, !sessionID.isEmpty else {
                return .allThreads
            }
            let messageSeq = components.queryItems?
                .first { $0.name == "message" || $0.name == "messageSeq" }?
                .value
                .flatMap(Int.init)
            return .session(id: sessionID, messageSeq: messageSeq)
        }

        // jaz://apps/{serverID}/{tool}, the desktop's /apps/$serverId/$tool route.
        if host == "apps", pathParts.count == 2 {
            return .app(serverID: pathParts[0], tool: pathParts[1])
        }

        return nil
    }
}

extension NavigationStore {
    func open(_ deepLink: JazDeepLink) {
        switch deepLink {
        case let .newChat(projectPath):
            showNewChat(projectPath: projectPath)
        case let .session(id, messageSeq):
            selectSession(id, messageSeq: messageSeq)
        case .allThreads:
            showAllThreads()
        case let .app(serverID, tool):
            route = .app(serverID: serverID, tool: tool)
        }
    }
}
