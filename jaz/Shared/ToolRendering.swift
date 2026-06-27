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
        guard let name else { return false }
        return name == "visualize_show_widget" ||
            name == "visualize:show_widget" ||
            name == "mcp_jaztools_visualize_show_widget"
    }

    static func isHiddenToolName(_ name: String?) -> Bool {
        guard let name else { return false }
        return name == "update_plan" ||
            name == "visualize_read_me" ||
            name == "visualize:read_me" ||
            name == "mcp_jaztools_visualize_read_me"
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
        let code = input["widget_code"] as? String ?? ""
        guard !title.isEmpty, !code.trimmed.isEmpty else { return nil }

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

        let baseTitle = name?.trimmed.isEmpty == false ? name ?? defaultTitle : defaultTitle
        let title = pending ? "\(baseTitle) running" : baseTitle
        return [
            title,
            arguments.map { displayJSON($0) },
            result
        ]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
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
