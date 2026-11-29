import SwiftUI

struct ToolDisplayRows: View {
    var groups: [ToolRendering.DisplayGroup<ACPToolCall>]
    var active = false
    var findHighlight: TextFindHighlight?
    var onOpenWebURL: (URL) -> Void
    var onArtifactPrompt: (String) -> Void

    var body: some View {
        let highlights = findHighlight.map { highlight in
            toolFindHighlights(
                groups.map { ($0.id, ToolRendering.searchableText(group: $0)) },
                startingAt: highlight
            )
        } ?? [:]
        ForEach(groups) { group in
            switch group {
            case let .run(_, calls):
                ToolRunDisclosure(
                    calls: calls,
                    active: active || calls.contains { ToolRendering.isRunningToolStatus($0.status) },
                    findHighlight: highlights[group.id],
                    onOpenWebURL: onOpenWebURL
                )
            case let .artifact(_, call):
                if let artifact = ToolRendering.artifact(for: call) {
                    ArtifactCard(
                        artifact: artifact,
                        pending: ToolRendering.isRunningToolStatus(call.status),
                        executionError: ToolRendering.artifactError(for: call),
                        onOpenURL: onOpenWebURL,
                        onSendPrompt: onArtifactPrompt,
                        findHighlight: highlights[group.id]
                    )
                } else {
                    ErrorNotice(
                        message: ToolRendering.invalidArtifactMessage,
                        findHighlight: highlights[group.id]
                    )
                }
            case let .app(_, call):
                if let deliverable = AppTool.deliverable(for: call) {
                    AppDeliverableCard(deliverable: deliverable, findHighlight: highlights[group.id])
                }
            }
        }
    }
}
