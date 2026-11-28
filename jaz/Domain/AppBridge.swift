import Foundation

/// What a published app's page may ask of Jaz through `window.jaz`, as
/// desktop's `appBridge.ts` hears it. A call exists only when the app
/// declares the capability it needs.
enum AppBridgeCall: Equatable, Sendable {
    enum Scope: String, Sendable {
        case personal
        case shared

        var capability: String { "storage:\(rawValue)" }
    }

    case storageGet(key: String, scope: Scope)
    case storageSet(key: String, value: String, scope: Scope, expectedRevision: Int?)
    case storageDelete(key: String, scope: Scope, expectedRevision: Int?)
    case storageList(prefix: String, scope: Scope)
    case aiComplete(prompt: String, system: String?, model: String?, maxTokens: Int?)
    case toolCall(tool: String, arguments: JSONValue, alias: String?)

    /// Whether the call changes what everyone with the app sees.
    var writesSharedStorage: Bool {
        switch self {
        case .storageSet(_, _, .shared, _), .storageDelete(_, .shared, _): true
        default: false
        }
    }

    init(method: String, params: [String: JSONValue], app: PublishedApp) throws {
        let capabilities = Set(app.capabilities ?? [])
        func require(_ capability: String) throws {
            guard capabilities.contains(capability) else {
                throw AppBridgeError.undeclared(capability)
            }
        }
        func storageScope() throws -> Scope {
            let scope: Scope = params["shared"] == .bool(true) ? .shared : .personal
            try require(scope.capability)
            return scope
        }
        let key = params["key"]?.string ?? ""
        let expectedRevision = params["expectedRevision"]?.integer

        switch method {
        case "storage.get":
            self = .storageGet(key: key, scope: try storageScope())
        case "storage.set":
            self = .storageSet(
                key: key,
                value: params["value"]?.string ?? "",
                scope: try storageScope(),
                expectedRevision: expectedRevision
            )
        case "storage.delete":
            self = .storageDelete(key: key, scope: try storageScope(), expectedRevision: expectedRevision)
        case "storage.list":
            self = .storageList(prefix: params["prefix"]?.string ?? "", scope: try storageScope())
        case "ai.complete":
            try require("ai:complete")
            self = .aiComplete(
                prompt: params["prompt"]?.string ?? "",
                system: params["system"]?.string,
                model: params["model"]?.string,
                maxTokens: params["maxTokens"]?.integer
            )
        case "tools.call":
            try require("tools:call")
            let tool = params["tool"]?.string?.trimmed ?? ""
            guard !tool.isEmpty, app.allowedTools?.contains(tool) == true else {
                throw AppBridgeError.toolNotAllowed(tool)
            }
            self = .toolCall(
                tool: tool,
                arguments: params["arguments"] ?? .object([:]),
                alias: params["alias"]?.string?.nilIfEmpty
            )
        default:
            throw AppBridgeError.unavailable(method)
        }
    }
}

enum AppBridgeError: LocalizedError, Equatable {
    case undeclared(String)
    case toolNotAllowed(String)
    case unavailable(String)
    case sharedWriteDeclined

    var errorDescription: String? {
        switch self {
        case let .undeclared(capability): "App does not declare \(capability)"
        case let .toolNotAllowed(tool): "Tool \"\(tool)\" is not in this app's allowed_tools list"
        case let .unavailable(method): "\(method) is not available on iOS"
        case .sharedWriteDeclined: "Shared storage write cancelled by user"
        }
    }
}

private extension JSONValue {
    var string: String? {
        if case let .string(value) = self { value } else { nil }
    }

    var integer: Int? {
        if case let .integer(value) = self { value } else { nil }
    }
}
