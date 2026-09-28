import Foundation

extension ToolRendering {
    static let invalidArtifactMessage = "Could not render artifact: invalid visualize:show_widget input."

    static func displayGroups(blocks: [MessageBlock]) -> [DisplayGroup<ACPToolCall>] {
        let calls = blocks
            .filter { $0.type == "tool" && !isHiddenToolName($0.name) }
            .map { block in
                nativeToolCall(
                    id: block.stableID,
                    name: block.name ?? "tool",
                    arguments: block.inputJSON,
                    result: block.result,
                    pending: isArtifactToolName(block.name)
                        ? block.result?.isEmpty != false
                        : block.result?.trimmed.isEmpty != false
                )
            }
        return displayGroups(calls, id: \.id, toolName: \.toolName)
    }

    static func displayGroups(tools: [LiveTool]) -> [DisplayGroup<ACPToolCall>] {
        let calls = tools
            .filter { !isHiddenToolName($0.name) }
            .map { tool in
                nativeToolCall(
                    id: tool.id,
                    name: tool.name,
                    arguments: tool.arguments,
                    result: tool.result,
                    pending: tool.result == nil
                )
            }
        return displayGroups(calls, id: \.id, toolName: \.toolName)
    }

    static func searchableText(groups: [DisplayGroup<ACPToolCall>]) -> String {
        groups.map { searchableText(group: $0) }.joined(separator: " ")
    }

    static func searchableText(group: DisplayGroup<ACPToolCall>) -> String {
        switch group {
        case let .run(_, calls):
            searchableText(calls: calls)
        case let .artifact(_, call):
            artifact(for: call).map {
                artifactSearchableText($0, executionError: artifactError(for: call))
            } ?? invalidArtifactMessage
        }
    }

    static func artifact(for call: ACPToolCall) -> ArtifactEvent? {
        guard case .object = call.rawInput else {
            return nil
        }
        return artifact(fromArguments: call.rawInput.map(formattedValue))
    }

    static func artifactError(for call: ACPToolCall) -> String? {
        artifactError(fromResult: call.rawOutput.map(formattedValue))
    }
}
