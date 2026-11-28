import Foundation

enum JazDeepLink: Hashable, Sendable {
    case newChat(projectPath: String?)
    case session(id: String, messageSeq: Int?, voice: Bool = false)
    case allThreads
    case app(serverID: String, tool: String)
    case publishedApp(String)
    case plugin(String)
    case bots
    case bot(id: String, voice: Bool = false)

    static func parse(_ url: URL) -> JazDeepLink? {
        // A bot mention in chat links to `bot:<id>`.
        if let id = BotDirectory.botID(fromTarget: url.absoluteString) {
            return .bot(id: id)
        }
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
            let voice = components.queryItems?.contains { $0.name == "voice" && $0.value == "1" } == true
            return .session(id: sessionID, messageSeq: messageSeq, voice: voice)
        }

        // jaz://apps/{serverID}/{tool}, the desktop's /apps/$serverId/$tool route.
        if host == "apps", pathParts.count == 2 {
            return .app(serverID: pathParts[0], tool: pathParts[1])
        }

        // jaz://apps/{id}, the desktop's /apps/$appId route.
        if host == "apps", pathParts.count == 1 {
            return .publishedApp(pathParts[0])
        }

        // jaz://plugins/{name}, the desktop's /plugins/$plugin route.
        if host == "plugins", pathParts.count == 1 {
            return .plugin(pathParts[0])
        }

        // jaz://bots and jaz://bots/{id}, the desktop's /bots/$botId route.
        if host == "bots" {
            guard let id = pathParts.first, !id.isEmpty else { return .bots }
            let voice = components.queryItems?.contains { $0.name == "voice" && $0.value == "1" } == true
            return .bot(id: id, voice: voice)
        }

        return nil
    }
}

extension NavigationStore {
    func open(_ deepLink: JazDeepLink) {
        switch deepLink {
        case let .newChat(projectPath):
            showNewChat(projectPath: projectPath)
        case let .session(id, messageSeq, voice):
            selectSession(id, voice: voice, messageSeq: messageSeq)
        case .allThreads:
            showAllThreads()
        case let .app(serverID, tool):
            route = .app(serverID: serverID, tool: tool)
        case let .publishedApp(id):
            showPublishedApp(id)
        case let .plugin(name):
            showPlugin(name)
        case .bots:
            showHome(.bots)
        case let .bot(id, voice):
            showBot(id, voice: voice)
        }
    }
}
