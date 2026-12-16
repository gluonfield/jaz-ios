import Foundation

extension ToolRendering {
    enum DisplayGroup: Identifiable {
        case run(id: String, items: [ACPToolCall])
        case artifact(id: String, item: ACPToolCall)
        /// An artifact `create_artifact` saved or holds for approval.
        case app(id: String, AppDeliverable)

        var id: String {
            switch self {
            case let .run(id, _): "run:\(id)"
            case let .artifact(id, _): "artifact:\(id)"
            case let .app(id, _): "app:\(id)"
            }
        }
    }

    static let invalidArtifactMessage = "Could not render widget: invalid show_widget input."

    static func runs(_ calls: [ACPToolCall]) -> [DisplayGroup] {
        ACPToolCall.groupedByPlugin(calls).compactMap { group in
            guard let first = group.first else { return nil }
            return .run(id: first.id, items: group)
        }
    }

    static func displayGroups(blocks: [MessageBlock]) -> [DisplayGroup] {
        var groups: [DisplayGroup] = []
        var run: [ACPToolCall] = []

        func flush() {
            groups += runs(run)
            run.removeAll(keepingCapacity: true)
        }

        for block in blocks where block.type == "tool" && !isHiddenToolName(block.name) {
            let artifact = isArtifactToolName(block.name)
            let call = nativeToolCall(
                id: block.stableID,
                name: block.name ?? "tool",
                arguments: block.inputJSON,
                result: block.result,
                pending: artifact ? block.result?.isEmpty != false : block.result?.trimmed.isEmpty != false
            )
            if artifact {
                flush()
                groups.append(.artifact(id: call.id, item: call))
            } else if let app = AppTool.deliverable(for: call) {
                flush()
                groups.append(.app(id: call.id, app))
            } else {
                run.append(call)
            }
        }
        flush()
        return groups
    }

    static func searchableText(groups: [DisplayGroup]) -> String {
        groups.map { searchableText(group: $0) }.joined(separator: " ")
    }

    static func searchableText(group: DisplayGroup) -> String {
        switch group {
        case let .run(_, calls):
            searchableText(calls: calls)
        case let .artifact(_, call):
            artifact(for: call).map {
                artifactSearchableText($0, executionError: artifactError(for: call))
            } ?? invalidArtifactMessage
        case let .app(_, app):
            app.searchableText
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
