import Foundation

enum ToolRendering {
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
              let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let input = parsed as? [String: Any]
        else { return nil }

        let title = (input["title"] as? String)?.trimmed ?? ""
        let code = input["widget_code"] as? String ?? ""
        guard !title.isEmpty, !code.trimmed.isEmpty else { return nil }

        return ArtifactEvent(
            title: title,
            widgetCode: code,
            loadingMessages: loadingMessages(from: input["loading_messages"]),
            artifactType: input["artifact_type"] as? String ?? "html",
            bytes: input["bytes"] as? Int
        )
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
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: pretty, encoding: .utf8)
        else { return raw }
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
