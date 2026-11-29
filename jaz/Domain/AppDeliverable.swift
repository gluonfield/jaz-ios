import Foundation

/// A draft `publish_app` staged because the app asks for more than a private
/// app gets, as saving it needs it.
nonisolated struct PendingAppDraft: Hashable, Sendable {
    var draftID: String
    var bundleSHA256: String
    /// The app this draft is the next version of.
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

/// What `publish_app` delivered to the thread, as desktop's `AppToolResult`.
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

    var title: String {
        switch self {
        case .saving: "Saving app…"
        case let .saved(_, title, _): title
        case let .pending(draft): draft.title
        }
    }
}

/// The words an app's card says, which a find in the thread also reads.
nonisolated enum AppDeliverableText {
    static func note(_ deliverable: AppDeliverable, now: Date = .now) -> String {
        switch deliverable {
        case .saving: "It will appear here in a moment."
        case .saved: "Saved to your Apps"
        case let .pending(draft) where draft.isExpired(at: now): "Not saved. Ask for it again to save it."
        case let .pending(draft): draft.approvals.isEmpty ? "Ready to save" : "Needs approval"
        }
    }

    static func searchable(_ deliverable: AppDeliverable) -> String {
        "\(deliverable.title) \(note(deliverable))"
    }
}

/// Reads `publish_app` calls, as desktop's `appTool.ts`.
nonisolated enum AppTool {
    /// `prepare_app_draft` staged drafts in transcripts saved before
    /// `publish_app` held them itself.
    private static let names = ["publish_app", "prepare_app_draft"]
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
        guard isDeferredCallToolName(call.toolName) || isDeferredCallToolName(call.title),
              case let .string(wrapped)? = record(call.rawInput)?["name"]
        else { return false }
        return isAppToolName(wrapped)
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
        let title = string(fields["title"])?.trimmed.nilIfEmpty ?? "Untitled App"
        let kind: AppKind = string(fields["kind"]) == AppKind.document.rawValue ? .document : .artifact
        if let appID = string(fields["app_id"]) {
            return appID.isEmpty ? nil : .saved(id: appID, title: title, kind: kind)
        }
        guard let draftID = string(fields["draft_id"])?.nilIfEmpty,
              let digest = string(fields["bundle_sha256"])?.nilIfEmpty
        else { return nil }
        return .pending(PendingAppDraft(
            draftID: draftID,
            bundleSHA256: digest,
            targetAppID: string(fields["target_app_id"])?.nilIfEmpty,
            title: title,
            kind: kind,
            capabilities: strings(fields["capabilities"]),
            allowedTools: strings(fields["allowed_tools"]),
            expiresAt: string(fields["expires_at"]) ?? ""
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
        if case let .string(text) = value {
            return JSONValue(text: text).flatMap { candidate($0, depth: depth + 1) }
        }
        guard case let .object(fields) = value, !isError(fields) else { return nil }
        if string(fields["app_id"]) != nil || (string(fields["draft_id"]) != nil && string(fields["bundle_sha256"]) != nil) {
            return fields
        }
        for key in ["draft", "structuredContent", "result"] {
            if let nested = candidate(fields[key], depth: depth + 1) {
                return nested
            }
        }
        if case let .array(parts)? = fields["content"] {
            for part in parts {
                if case let .string(text)? = record(part)?["text"],
                   let nested = candidate(.string(text), depth: depth + 1) {
                    return nested
                }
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

    private static func record(_ value: JSONValue?) -> [String: JSONValue]? {
        switch value {
        case let .object(fields)?: fields
        case let .string(text)?: JSONValue(text: text).flatMap { record($0) }
        default: nil
        }
    }

    private static func string(_ value: JSONValue?) -> String? {
        if case let .string(text)? = value { return text }
        return nil
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        guard case let .array(items)? = value else { return [] }
        return items.compactMap { string($0) }
    }
}

/// An artifact or a document saved to the person's Apps in one request, with
/// its own sandboxed storage and nothing that needs approval: desktop's
/// `saveApp`.
nonisolated struct AppBundleInput: Encodable, Hashable, Sendable {
    var sourceThreadID: String?
    var title: String
    var kind: String
    var html: String?
    var markdown: String?
    var capabilities = ["storage:personal"]

    enum CodingKeys: String, CodingKey {
        case sourceThreadID = "source_thread_id"
        case title, kind, html, markdown, capabilities
    }

    static func artifact(_ artifact: ArtifactEvent, sourceThreadID: String?) -> AppBundleInput {
        AppBundleInput(
            sourceThreadID: sourceThreadID?.nilIfEmpty,
            title: artifact.title.trimmed.nilIfEmpty ?? "Artifact",
            kind: AppKind.artifact.rawValue,
            html: artifact.widgetCode
        )
    }

    /// A Markdown document under its first heading, or its file's name.
    static func document(markdown: String, path: String, sourceThreadID: String?) -> AppBundleInput {
        let heading = markdown.firstMatch(of: /(?m)^#[ \t]+(.+)$/).map { String($0.1).trimmed }
        return AppBundleInput(
            sourceThreadID: sourceThreadID?.nilIfEmpty,
            title: heading?.nilIfEmpty ?? (path as NSString).lastPathComponent.nilIfEmpty ?? "Document",
            kind: AppKind.document.rawValue,
            markdown: markdown
        )
    }
}
