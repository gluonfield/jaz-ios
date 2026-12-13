import Foundation

private final class ToolRenderingCacheKey: NSObject {
    let raw: String
    private let storedHash: Int

    init(raw: String) {
        self.raw = raw
        var hasher = Hasher()
        hasher.combine(raw)
        storedHash = hasher.finalize()
    }

    override var hash: Int { storedHash }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ToolRenderingCacheKey else { return false }
        return raw == other.raw
    }
}

private final class ToolRenderingStringCacheEntry {
    let value: String

    init(_ value: String) {
        self.value = value
    }
}

private final class ToolRenderingArtifactCacheEntry {
    let value: ArtifactEvent

    init(_ value: ArtifactEvent) {
        self.value = value
    }
}

enum ToolRendering {
    enum DisplayGroup<Element>: Identifiable {
        case run(id: String, items: [Element])
        case artifact(id: String, item: Element)
        /// An app `publish_app` saved or holds for approval.
        case app(id: String, AppDeliverable)

        var id: String {
            switch self {
            case let .run(id, _): "run:\(id)"
            case let .artifact(id, _): "artifact:\(id)"
            case let .app(id, _): "app:\(id)"
            }
        }
    }

    enum Category: String, Hashable, Sendable {
        case agent
        case webSearch
        case webFetch
        case edit
        case read
        case search
        case image
        case command
        case mcp
        case tool
    }

    struct WebResult: Identifiable, Hashable, Sendable {
        var url: String
        var title: String

        var id: String { url }
    }

    enum Preview: Hashable, Sendable {
        case webResults(total: Int, items: [WebResult])
        case webFetch(WebResult)
    }

    struct Presentation: Hashable, Sendable {
        var category: Category
        var label: String
        var meta: String
        var output: JSONValue?
        var command: String?
        var description: String?
        var preview: Preview?
    }

    private struct ToolIdentity {
        var category: Category?
        var label: String
    }

    private static let toolNames: [String: ToolIdentity] = [
        "agent": ToolIdentity(label: "Agent"),
        "applypatch": ToolIdentity(category: .edit, label: "Edit file"),
        "bash": ToolIdentity(category: .command, label: "Bash"),
        "edit": ToolIdentity(category: .edit, label: "Edit"),
        "execcommand": ToolIdentity(category: .command, label: "Command"),
        "glob": ToolIdentity(category: .search, label: "Glob"),
        "grep": ToolIdentity(category: .search, label: "Grep"),
        "ls": ToolIdentity(category: .read, label: "List files"),
        "multiedit": ToolIdentity(category: .edit, label: "Edit"),
        "notebookedit": ToolIdentity(category: .edit, label: "Edit notebook"),
        "notebookread": ToolIdentity(category: .read, label: "Read notebook"),
        "read": ToolIdentity(category: .read, label: "Read"),
        "readmcpresource": ToolIdentity(category: .read, label: "Read resource"),
        "task": ToolIdentity(label: "Task"),
        "toolsearch": ToolIdentity(category: .search, label: "Find tool"),
        "todowrite": ToolIdentity(label: "Update plan"),
        "updateplan": ToolIdentity(label: "Update plan"),
        "viewimage": ToolIdentity(category: .image, label: "View image"),
        "webfetch": ToolIdentity(category: .webFetch, label: "Web fetch"),
        "websearch": ToolIdentity(category: .webSearch, label: "Web search"),
        "write": ToolIdentity(category: .edit, label: "Write"),
        "writestdin": ToolIdentity(category: .command, label: "Terminal input")
    ]

    private static let displayJSONCache: NSCache<ToolRenderingCacheKey, ToolRenderingStringCacheEntry> = {
        let cache = NSCache<ToolRenderingCacheKey, ToolRenderingStringCacheEntry>()
        cache.countLimit = 1_000
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private static let artifactCache: NSCache<ToolRenderingCacheKey, ToolRenderingArtifactCacheEntry> = {
        let cache = NSCache<ToolRenderingCacheKey, ToolRenderingArtifactCacheEntry>()
        cache.countLimit = 300
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func isArtifactToolName(_ name: String?) -> Bool {
        switch name {
        case "show_artifact", "mcp_jaztools_show_artifact",
             "visualise_show_widget", "mcp_jaztools_visualise_show_widget",
             "visualize_show_widget", "mcp_jaztools_visualize_show_widget", "visualize:show_widget":
            true
        default:
            false
        }
    }

    static func displayGroups<Element>(
        _ items: [Element],
        id: (Element) -> String,
        toolName: (Element) -> String?,
        app: (Element) -> AppDeliverable?
    ) -> [DisplayGroup<Element>] {
        var groups: [DisplayGroup<Element>] = []
        var run: [Element] = []

        func flushRun() {
            guard let first = run.first else { return }
            groups.append(.run(id: id(first), items: run))
            run.removeAll(keepingCapacity: true)
        }

        for item in items {
            if isArtifactToolName(toolName(item)) {
                flushRun()
                groups.append(.artifact(id: id(item), item: item))
            } else if let app = app(item) {
                flushRun()
                groups.append(.app(id: id(item), app))
            } else {
                run.append(item)
            }
        }
        flushRun()
        return groups
    }

    static func isHiddenToolName(_ name: String?) -> Bool {
        switch name {
        case "update_plan",
             "artifact_guide", "mcp_jaztools_artifact_guide",
             "visualise_read_me", "mcp_jaztools_visualise_read_me",
             "visualize_read_me", "mcp_jaztools_visualize_read_me", "visualize:read_me":
            true
        default:
            false
        }
    }

    static func artifact(fromArguments raw: String?) -> ArtifactEvent? {
        guard let raw,
              !raw.isEmpty
        else { return nil }

        let key = ToolRenderingCacheKey(raw: raw)
        if let cached = artifactCache.object(forKey: key) {
            return cached.value
        }

        guard
              let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let input = parsed as? [String: Any]
        else { return nil }

        let title = (input["title"] as? String)?.trimmed ?? ""
        let html = input["html"]
        let source = (html is NSNull ? nil : html) ?? input["widget_code"]
        guard let code = source as? String, !title.isEmpty, !code.trimmed.isEmpty else { return nil }

        let artifact = ArtifactEvent(
            title: title,
            widgetCode: code,
            loadingMessages: loadingMessages(from: input["loading_messages"]),
            artifactType: input["artifact_type"] as? String ?? "html",
            bytes: input["bytes"] as? Int
        )
        artifactCache.setObject(
            ToolRenderingArtifactCacheEntry(artifact),
            forKey: key,
            cost: max(1, artifact.widgetCode.utf16.count * 2 + raw.utf16.count)
        )
        return artifact
    }

    static func artifactError(fromResult raw: String?) -> String? {
        guard let raw,
              let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let result = parsed as? [String: Any],
              result["status"] as? String == "error"
        else { return nil }
        let message = (result["error"] as? String)?.trimmed ?? ""
        return message.isEmpty ? "Artifact failed." : message
    }

    static func displayJSON(_ raw: String) -> String {
        let key = ToolRenderingCacheKey(raw: raw)
        if let cached = displayJSONCache.object(forKey: key) {
            return cached.value
        }
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: pretty, encoding: .utf8)
        else { return raw }
        displayJSONCache.setObject(
            ToolRenderingStringCacheEntry(string),
            forKey: key,
            cost: max(1, raw.utf16.count + string.utf16.count)
        )
        return string
    }

    static func visibleToolSearchableText(
        name: String?,
        arguments: String?,
        result: String?,
        pending: Bool = false,
        defaultTitle: String = "tool"
    ) -> String {
        if isArtifactToolName(name),
           let artifact = artifact(fromArguments: arguments) {
            return artifactSearchableText(artifact, executionError: artifactError(fromResult: result))
        }

        let call = nativeToolCall(
            id: defaultTitle,
            name: name?.trimmed.isEmpty == false ? name ?? defaultTitle : defaultTitle,
            arguments: arguments,
            result: result,
            pending: pending
        )
        return searchableText(calls: [call])
    }

    static func nativeToolCall(
        id: String,
        name: String,
        arguments: String?,
        result: String?,
        pending: Bool
    ) -> ACPToolCall {
        ACPToolCall(
            id: id,
            status: pending ? "running" : "completed",
            toolName: name,
            rawInput: arguments.flatMap(jsonValue(from:)),
            rawOutput: result.map(JSONValue.string)
        )
    }

    static func presentation(for call: ACPToolCall) -> Presentation {
        let category = category(for: call)
        let command = commandText(call.rawInput)
        let description = readField(call.rawInput, key: "description")
        let results = category == .webSearch ? webResults(call.content) : []
        let fetch = category == .webFetch ? fetchURL(call) : ""
        return Presentation(
            category: category,
            label: callLabel(call, category: category, command: command, description: description),
            meta: callMeta(call, category: category, totalResults: results.count),
            output: call.rawOutput ?? previewOutput(call.content),
            command: command.nilIfEmpty,
            description: description.nilIfEmpty,
            preview: !results.isEmpty
                ? .webResults(total: results.count, items: Array(results.prefix(3)))
                : (!fetch.isEmpty && normalized(call.status) != "failed"
                    ? .webFetch(WebResult(url: fetch, title: domain(fetch).nilIfEmpty ?? fetch))
                    : nil)
        )
    }

    static func category(for call: ACPToolCall) -> Category {
        if call.pluginCall != nil { return .mcp }
        if agentToolLabel(call) != nil {
            return .agent
        }
        if let category = toolNames[toolNameKey(call.toolName)]?.category {
            return category
        }
        switch normalized(call.kind) {
        case "delete", "edit", "move": return .edit
        case "execute": return .command
        case "fetch": return .webFetch
        case "read": return .read
        case "search": return .search
        default: break
        }

        let title = call.title ?? call.id
        if matches(title, #"^edit\s"#) { return .edit }
        if matches(title, #"^read\s"#) { return .read }
        if matches(title, #"^search\s"#) { return .search }
        if matches(title, #"^view image\s"#) { return .image }
        if matches(title, #"^(command\s+-v|npx\s|npm\s|bun\s|go\s|git\s|python3?\s|tidy\s|wc\s|rg\s)"#) {
            return .command
        }
        return .tool
    }

    nonisolated static func isRunningToolStatus(_ status: String?) -> Bool {
        ["pending", "in_progress", "in-progress", "running"].contains(normalized(status))
    }

    static func toolRunLabel(_ calls: [ACPToolCall]) -> String {
        if !showsRunSummary(calls), let call = calls.first {
            return presentation(for: call).label
        }
        if let plugin = calls.first?.pluginCall {
            let failures = calls.filter { isFailed($0) }.count
            let label = "\(plugin.pluginName ?? plugin.displayTitle) · \(calls.count) calls"
            return failures > 0 ? "\(label), \(failures) failed" : label
        }
        var counts: [Category: Int] = [:]
        var order: [Category] = []
        var failures = 0
        for call in calls {
            let category = category(for: call)
            if counts[category] == nil {
                order.append(category)
            }
            counts[category, default: 0] += 1
            if normalized(call.status) == "failed" {
                failures += 1
            }
        }
        let label = order.map { category -> String in
            let singular = counts[category] == 1
            switch category {
            case .agent: return "worked with \(singular ? "an agent" : "agents")"
            case .webSearch: return "searched the web"
            case .webFetch: return "visited \(singular ? "a page" : "pages")"
            case .edit: return "edited \(singular ? "a file" : "files")"
            case .read: return "read \(singular ? "a file" : "files")"
            case .search: return "searched \(singular ? "once" : "files")"
            case .image: return "viewed \(singular ? "an image" : "images")"
            case .command: return "ran \(singular ? "a command" : "commands")"
            case .mcp, .tool: return "used \(singular ? "a tool" : "\(counts[category] ?? 0) tools")"
            }
        }.joined(separator: ", ")
        let sentence = label.prefix(1).uppercased() + String(label.dropFirst())
        return failures > 0 ? "\(sentence), \(failures) failed" : sentence
    }

    static func hasToolCallDetail(_ call: ACPToolCall) -> Bool {
        let rendered = presentation(for: call)
        return call.title?.isEmpty == false ||
            call.toolName?.isEmpty == false ||
            call.status?.isEmpty == false ||
            hasRawValue(call.rawInput) ||
            hasRawValue(rendered.output) ||
            !(call.content ?? []).isEmpty
    }

    static func hasRawDetails(_ call: ACPToolCall) -> Bool {
        let rendered = presentation(for: call)
        return hasRawValue(call.rawInput) || hasRawValue(rendered.output)
    }

    /// Whether a call has anything to open: raw input or output, a result
    /// preview or a diff.
    static func hasOpenableDetails(_ call: ACPToolCall) -> Bool {
        hasRawDetails(call) || presentation(for: call).preview != nil || !diffContent(call).isEmpty
    }

    static func isFailed(_ call: ACPToolCall) -> Bool {
        normalized(call.status) == "failed"
    }

    static func searchableText(calls: [ACPToolCall]) -> String {
        findPassages(calls: calls).joined(separator: " ")
    }

    static func findPassages(calls: [ACPToolCall]) -> [String] {
        ACPToolCall.groupedByPlugin(calls).flatMap { group in
            let summary = showsRunSummary(group) ? [toolRunLabel(group)] : []
            return summary + group.flatMap { findPassages(call: $0) }
        }
    }

    static func showsRunSummary(_ calls: [ACPToolCall]) -> Bool {
        calls.count > 1
    }

    static func searchableText(call: ACPToolCall) -> String {
        findPassages(call: call).joined(separator: " ")
    }

    private static func findPassages(call: ACPToolCall) -> [String] {
        let rendered = presentation(for: call)
        return [
            rendered.label,
            rendered.meta,
            call.rawInput.map(formattedValue),
            rendered.output.map(formattedValue)
        ]
        .compactMap { $0?.trimmed }
        .filter { !$0.isEmpty }
    }

    static func formattedValue(_ value: JSONValue) -> String {
        if case let .string(raw) = value {
            guard let data = raw.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
                  let string = String(data: pretty, encoding: .utf8)
            else { return raw }
            return string
        }
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: pretty, encoding: .utf8)
        else { return String(describing: value) }
        return string
    }

    static func diffContent(_ call: ACPToolCall) -> [ACPToolContent] {
        (call.content ?? []).filter { block in
            block.type == "diff" && (block.oldText ?? "") != (block.newText ?? "")
        }
    }

    private static func jsonValue(from raw: String) -> JSONValue {
        guard let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return .string(raw) }
        return value
    }

    private static func toolNameKey(_ name: String?) -> String {
        (name ?? "").lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" }
    }

    nonisolated private static func normalized(_ value: String?) -> String {
        (value ?? "").trimmed.lowercased()
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func agentToolLabel(_ call: ACPToolCall) -> String? {
        let input = objectValue(call.rawInput) ?? [:]
        let receivers: [JSONValue]?
        if case let .array(value)? = input["receiverThreadIds"] {
            receivers = value
        } else {
            receivers = nil
        }
        let collaboration: Bool
        if case .string? = input["senderThreadId"], receivers != nil {
            collaboration = true
        } else {
            collaboration = false
        }
        let action: String
        if let name = call.toolName, name.hasPrefix("codex.") {
            action = String(name.dropFirst("codex.".count))
        } else if case .string? = input["agentThreadId"],
                  case let .string(activity)? = input["activityKind"] {
            action = activity
        } else if collaboration {
            action = call.title ?? ""
        } else {
            return nil
        }
        if action == "completed" {
            return normalized(call.status) == "failed" ? "Agent failed" : "Agent finished"
        }
        let verbs: (active: String, completed: String, verb: String)
        switch action {
        case "spawnAgent", "started": verbs = ("Creating", "Created", "create")
        case "sendInput": verbs = ("Messaging", "Messaged", "message")
        case "resumeAgent": verbs = ("Resuming", "Resumed", "resume")
        case "wait": verbs = ("Waiting for", "Waited for", "wait for")
        case "closeAgent": verbs = ("Closing", "Closed", "close")
        case "interacted": verbs = ("Interacting with", "Interacted with", "interact with")
        case "interrupted": verbs = ("Interrupting", "Interrupted", "interrupt")
        default: return nil
        }
        let count = collaboration ? (receivers?.count ?? 1) : 1
        let target = count > 1 ? "\(count) agents" : "an agent"
        if normalized(call.status) == "failed" {
            return "Failed to \(verbs.verb) \(target)"
        }
        return "\(isRunningToolStatus(call.status) ? verbs.active : verbs.completed) \(target)"
    }

    private static func cleanTitle(_ title: String?) -> String {
        var text = (title ?? "").trimmed
        while text.first == "\"" { text.removeFirst() }
        while text.last == "\"" { text.removeLast() }
        if text.last == ":" { text.removeLast() }
        return text.trimmed
    }

    private static func objectValue(_ value: JSONValue?) -> [String: JSONValue]? {
        var value = value
        if case let .string(raw) = value {
            value = jsonValue(from: raw)
        }
        guard case let .object(object) = value else { return nil }
        return object
    }

    private static func readField(_ value: JSONValue?, key: String) -> String {
        guard let object = objectValue(value),
              case let .string(field)? = object[key]
        else { return "" }
        return field.trimmed
    }

    private static func stringArray(_ value: JSONValue?) -> [String] {
        guard case let .array(items) = value else { return [] }
        return items.compactMap { item in
            guard case let .string(value) = item else { return nil }
            return value
        }
    }

    private static func searchQuery(_ call: ACPToolCall) -> String {
        let title = cleanTitle(call.title)
        let explicit = readField(call.rawInput, key: "query")
        if !explicit.isEmpty { return explicit }
        if matches(title, #"^(web|x) search$"#) { return "" }
        return title.replacingOccurrences(
            of: #"^(web|x) search:\s*"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    private static func fetchURL(_ call: ACPToolCall) -> String {
        let explicit = readField(call.rawInput, key: "url")
        if !explicit.isEmpty { return explicit }
        if let url = firstURL(in: call.title ?? "") { return url }
        for block in call.content ?? [] {
            if block.type == "link", let uri = block.uri, !uri.isEmpty { return uri }
            if let text = block.text, let url = firstURL(in: text) { return url }
        }
        return ""
    }

    private static func previewOutput(_ content: [ACPToolContent]?) -> JSONValue? {
        let text = (content ?? []).compactMap { block -> String? in
            switch block.type {
            case "text": return block.text
            case "link":
                guard let uri = block.uri else { return nil }
                return block.title.map { "\($0) — \(uri)" } ?? uri
            case "diff":
                let prefix = block.path.map { "# \($0)\n" } ?? ""
                return prefix + (block.newText ?? "")
            default: return nil
            }
        }.joined(separator: "\n\n").trimmed
        return text.isEmpty ? nil : .string(text)
    }

    private static func commandText(_ input: JSONValue?) -> String {
        guard let object = objectValue(input) else { return "" }
        for key in ["command", "cmd", "script"] {
            if case let .string(value)? = object[key], !value.trimmed.isEmpty {
                return value.trimmed
            }
            let parts = stringArray(object[key])
            if !parts.isEmpty { return parts.joined(separator: " ") }
        }
        return ""
    }

    private static func inputHint(_ input: JSONValue?) -> String {
        for key in ["file_path", "path", "target_file", "target_directory", "pattern", "query", "url"] {
            let value = readField(input, key: key)
            if !value.isEmpty { return value }
        }
        return ""
    }

    private static func callLabel(
        _ call: ACPToolCall,
        category: Category,
        command: String,
        description: String
    ) -> String {
        if let plugin = call.pluginCall { return plugin.displayTitle }
        if let label = agentToolLabel(call) { return label }
        if category == .webSearch { return searchQuery(call).nilIfEmpty ?? "Web search" }
        if category == .webFetch {
            let url = fetchURL(call)
            return domain(url).nilIfEmpty ?? url.nilIfEmpty ?? call.title ?? "Web fetch"
        }
        if category == .command {
            return description.nilIfEmpty ?? command.nilIfEmpty ?? cleanTitle(call.title).nilIfEmpty ?? toolNameLabel(call.toolName).nilIfEmpty ?? "Command"
        }
        let title = cleanTitle(call.title)
        let hint = inputHint(call.rawInput)
        if !title.isEmpty, !hint.isEmpty, !title.contains(hint) { return "\(title) · \(hint)" }
        return title.nilIfEmpty ?? hint.nilIfEmpty ?? toolNameLabel(call.toolName).nilIfEmpty ?? "Tool"
    }

    /// A failed agent action already says so in its label.
    private static func callMeta(_ call: ACPToolCall, category: Category, totalResults: Int) -> String {
        if normalized(call.status) == "failed" { return category == .agent ? "" : "failed" }
        if totalResults > 0 { return "\(totalResults) result\(totalResults == 1 ? "" : "s")" }
        if let elapsed = call.runtime?.elapsedTimeSeconds {
            return elapsed < 10 ? String(format: "%.1fs", elapsed) : "\(Int(elapsed.rounded()))s"
        }
        if isRunningToolStatus(call.status) { return "" }
        let status = normalized(call.status)
        if !status.isEmpty, !["completed", "complete", "done"].contains(status) {
            return call.status ?? ""
        }
        return ""
    }

    private static func toolNameLabel(_ name: String?) -> String {
        toolNames[toolNameKey(name)]?.label ?? name ?? ""
    }

    private static func webResults(_ content: [ACPToolContent]?) -> [WebResult] {
        var results: [WebResult] = []
        var seen = Set<String>()
        for block in content ?? [] {
            let result: WebResult?
            if block.type == "link", let uri = block.uri {
                result = WebResult(url: uri, title: block.title?.nilIfEmpty ?? domain(uri))
            } else if block.type == "text", let text = block.text {
                result = parseResultText(text)
            } else {
                result = nil
            }
            guard let result, !seen.contains(result.url) else { continue }
            seen.insert(result.url)
            results.append(result)
        }
        return results
    }

    private static func parseResultText(_ raw: String) -> WebResult? {
        let text = raw.trimmed
        if let range = text.range(of: #"https?://[^\s)]+"#, options: .regularExpression) {
            let url = String(text[range])
            let title = text.replacingCharacters(in: range, with: "")
                .replacingOccurrences(of: "(", with: "")
                .replacingOccurrences(of: ")", with: "")
                .trimmed
            return WebResult(url: url, title: title.nilIfEmpty ?? domain(url))
        }
        return nil
    }

    private static func firstURL(in text: String) -> String? {
        guard let range = text.range(of: #"https?://[^\s)]+"#, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    static func domain(_ raw: String) -> String {
        guard let host = URLComponents(string: raw)?.host else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func hasRawValue(_ value: JSONValue?) -> Bool {
        guard let value else { return false }
        switch value {
        case .null: return false
        case let .string(text): return !text.isEmpty
        default: return true
        }
    }

    static func artifactSearchableText(_ artifact: ArtifactEvent, executionError: String?) -> String {
        [
            artifact.title.trimmed.isEmpty ? "Artifact" : artifact.title,
            artifact.artifactType,
            artifact.bytes.map { renderedSizeLabel($0) },
            executionError,
            artifact.widgetCode
        ]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func loadingMessages(from value: Any?) -> [String]? {
        guard let values = value as? [Any] else { return nil }
        let messages = values
            .compactMap { value -> String? in
                let message = (value as? String)?.trimmed ?? ""
                return message.isEmpty ? nil : message
            }
            .prefix(4)
        return messages.isEmpty ? nil : Array(messages)
    }

    private static func renderedSizeLabel(_ size: Int) -> String {
        if size < 1_024 { return "\(size) B" }
        if size < 1_024 * 1_024 { return "\(size / 1_024) KB" }
        return String(format: "%.1f MB", Double(size) / Double(1_024 * 1_024))
    }
}
