import Foundation

/// A draft `create_artifact` staged because the app asks for more than a
/// private app gets, as saving it needs it.
nonisolated struct PendingAppDraft: Hashable, Sendable {
    var draftID: String
    var bundleSHA256: String
    /// The app this draft updates.
    var targetAppID: String?
    var title: String
    var kind: AppKind
    var capabilities: [String]
    var allowedTools: [String]
    var expiresAt: String

    /// What the person approves before the app is saved.
    var approvals: [AppApproval] {
        AppApproval.needed(capabilities: capabilities, allowedTools: allowedTools)
    }

    func isExpired(at now: Date = .now) -> Bool {
        ISODate.parse(expiresAt).map { $0 <= now } ?? false
    }
}

/// One thing an app may do only once the person has allowed it: anything
/// beyond its own sandboxed storage, as desktop's `elevatedCapabilities`.
nonisolated enum AppApproval: Hashable, Sendable {
    case ai
    case tools([String])
    /// Privileges only Jaz on a computer grants; the app runs without them here.
    case desktop
    /// A capability this build does not know by name.
    case other(String)

    static func needed(capabilities: [String], allowedTools: [String]) -> [AppApproval] {
        var approvals: [AppApproval] = []
        for capability in capabilities where !capability.hasPrefix("storage:") {
            let approval: AppApproval = switch capability {
            case "ai:complete": .ai
            case "tools:call": .tools(allowedTools)
            case _ where capability.hasPrefix("desktop:"): .desktop
            default: .other(capability)
            }
            if !approvals.contains(approval) {
                approvals.append(approval)
            }
        }
        return approvals
    }
}

/// What `create_artifact` delivered to the thread, as desktop's `AppToolResult`.
nonisolated enum AppDeliverable: Hashable, Sendable {
    /// The call is still running.
    case saving
    case saved(id: String, title: String, kind: AppKind)
    /// Held until the person approves its capabilities.
    case pending(PendingAppDraft)

    init(app: PublishedApp) {
        self = .saved(id: app.id, title: app.title, kind: app.appKind)
    }

    var savedAppID: String? {
        if case let .saved(id, _, _) = self { return id }
        return nil
    }

    /// A draft the person approved is its app from then on. `saved` names
    /// the app each approved draft became, by the draft's id.
    func approved(_ saved: [String: PublishedApp]) -> AppDeliverable {
        if case let .pending(draft) = self, let app = saved[draft.draftID] {
            return AppDeliverable(app: app)
        }
        return self
    }

    var title: String {
        switch self {
        case .saving: "Saving artifact…"
        case let .saved(_, title, _): title
        case let .pending(draft): draft.title
        }
    }

    func note(now: Date = .now) -> String {
        switch self {
        case .saving: "It will appear here in a moment."
        case .saved: "Saved to your Artifacts"
        case let .pending(draft) where draft.isExpired(at: now): "Not saved. Ask for it again to save it."
        case let .pending(draft): draft.approvals.isEmpty ? "Ready to save" : "Needs approval"
        }
    }

    /// The words its card says, which a find in the thread also reads.
    var searchableText: String {
        "\(title) \(note())"
    }
}

/// Reads `create_artifact` calls, as desktop's `appTool.ts`.
nonisolated enum AppTool {
    /// Transcripts saved before the rename call it `publish_app`, and older
    /// ones staged drafts with `prepare_app_draft`.
    private static let names = ["create_artifact", "publish_app", "prepare_app_draft"]
    private static let maxDepth = 6

    static func isAppToolName(_ name: String?) -> Bool {
        guard let name else { return false }
        return names.contains { tool in
            name == tool || name == "mcp_jaztools_\(tool)" || name.hasSuffix(".\(tool)") || name.hasSuffix("__\(tool)")
        }
    }

    /// A call to the tool, directly or through an agent's deferred `call_tool`.
    static func isAppToolCall(_ call: ACPToolCall) -> Bool {
        if isAppToolName(call.toolName) || isAppToolName(call.title) {
            return true
        }
        guard isDeferredCallToolName(call.toolName) || isDeferredCallToolName(call.title) else { return false }
        return isAppToolName(record(call.rawInput)?["name"]?.string)
    }

    /// What a call shows as its own card: a running call is saving, a
    /// finished one is its app or its draft. A failed save shows no card and
    /// stays an ordinary tool row.
    static func deliverable(for call: ACPToolCall) -> AppDeliverable? {
        guard isAppToolCall(call) else { return nil }
        if let result = result(output: call.rawOutput) {
            return result
        }
        return ToolRendering.isRunningToolStatus(call.status) ? .saving : nil
    }

    static func result(output: JSONValue?) -> AppDeliverable? {
        guard let fields = candidate(output, depth: 0) else { return nil }
        let title = fields["title"]?.string?.trimmed.nilIfEmpty ?? "Untitled artifact"
        let kind: AppKind = fields["kind"]?.string == AppKind.document.rawValue ? .document : .artifact
        if let appID = fields["app_id"]?.string {
            return appID.isEmpty ? nil : .saved(id: appID, title: title, kind: kind)
        }
        guard let draftID = fields["draft_id"]?.string?.nilIfEmpty,
              let digest = fields["bundle_sha256"]?.string?.nilIfEmpty
        else { return nil }
        return .pending(PendingAppDraft(
            draftID: draftID,
            bundleSHA256: digest,
            targetAppID: fields["target_app_id"]?.string?.nilIfEmpty,
            title: title,
            kind: kind,
            capabilities: strings(fields["capabilities"]),
            allowedTools: strings(fields["allowed_tools"]),
            expiresAt: fields["expires_at"]?.string ?? ""
        ))
    }

    private static func isDeferredCallToolName(_ name: String?) -> Bool {
        guard let name else { return false }
        return name == "call_tool" || name.hasSuffix(".call_tool") || name.hasSuffix("__call_tool") || name.hasSuffix("_call_tool")
    }

    /// The object that names the app or its draft, wherever an agent's
    /// harness wrapped it: as JSON text, under `structuredContent` or
    /// `result`, or in an MCP result's text parts.
    private static func candidate(_ value: JSONValue?, depth: Int) -> [String: JSONValue]? {
        guard depth <= maxDepth, let value else { return nil }
        if let text = value.string {
            return JSONValue(text: text).flatMap { candidate($0, depth: depth + 1) }
        }
        guard let fields = value.object, !isError(fields) else { return nil }
        if fields["app_id"]?.string != nil || (fields["draft_id"]?.string != nil && fields["bundle_sha256"]?.string != nil) {
            return fields
        }
        for key in ["draft", "structuredContent", "result"] {
            if let nested = candidate(fields[key], depth: depth + 1) {
                return nested
            }
        }
        for part in fields["content"]?.array ?? [] {
            if let text = part.object?["text"]?.string, let nested = candidate(.string(text), depth: depth + 1) {
                return nested
            }
        }
        return nil
    }

    private static func isError(_ fields: [String: JSONValue]) -> Bool {
        if fields["isError"] == .bool(true) {
            return true
        }
        switch fields["error"] {
        case nil, .null?, .bool(false)?, .string("")?: return false
        default: return true
        }
    }

    /// A call's input as its fields; some agents report it as JSON text.
    private static func record(_ value: JSONValue?) -> [String: JSONValue]? {
        value?.object ?? value?.string.flatMap(JSONValue.init(text:))?.object
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        (value?.array ?? []).compactMap(\.string)
    }
}

/// An artifact or a document saved to the person's Artifacts in one request,
/// with its own sandboxed storage and nothing that needs approval: desktop's
/// `saveApp`.
nonisolated struct AppBundleInput: Encodable, Hashable, Sendable {
    var sourceThreadID: String?
    var sourceKey: String? = nil
    var title: String
    var kind: AppKind
    var html: String?
    var markdown: String?
    var capabilities = ["storage:personal"]

    enum CodingKeys: String, CodingKey {
        case sourceThreadID = "source_thread_id"
        case sourceKey = "source_key"
        case title, kind, html, markdown, capabilities
    }

    static func artifact(_ artifact: ArtifactEvent, sourceThreadID: String?) -> AppBundleInput {
        let hash = artifact.widgetCode.utf16.reduce(Int32.zero) { ($0 &* 31) &+ Int32($1) }
        return AppBundleInput(
            sourceThreadID: sourceThreadID?.nilIfEmpty,
            sourceKey: "artifact:\(artifact.title):\(hash)",
            title: artifact.title.trimmed.nilIfEmpty ?? "Artifact",
            kind: .artifact,
            html: artifact.widgetCode
        )
    }

    /// A Markdown document under its first heading, or its file's name.
    static func document(markdown: String, path: String, sourceThreadID: String?) -> AppBundleInput {
        let heading = markdown.firstMatch(of: /(?m)^#[ \t]+(.+)$/).map { String($0.1).trimmed }
        return AppBundleInput(
            sourceThreadID: sourceThreadID?.nilIfEmpty,
            sourceKey: path.nilIfEmpty,
            title: heading?.nilIfEmpty ?? (path as NSString).lastPathComponent.nilIfEmpty ?? "Document",
            kind: .document,
            markdown: markdown
        )
    }
}
