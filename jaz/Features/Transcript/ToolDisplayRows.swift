import SwiftUI

struct ToolDisplayRows: View {
    var groups: [ToolRendering.DisplayGroup<ACPToolCall>]
    var active = false
    var onOpenWebURL: (URL) -> Void
    var onArtifactPrompt: (String) -> Void

    var body: some View {
        ForEach(groups) { group in
            switch group {
            case let .run(_, calls):
                ToolRunDisclosure(
                    calls: calls,
                    active: active || calls.contains { ToolRendering.isRunningToolStatus($0.status) },
                    onOpenWebURL: onOpenWebURL
                )
            case let .artifact(_, call):
                if let artifact = ToolRendering.artifact(for: call) {
                    ArtifactCard(
                        artifact: artifact,
                        pending: ToolRendering.isRunningToolStatus(call.status),
                        executionError: ToolRendering.artifactError(for: call),
                        onOpenURL: onOpenWebURL,
                        onSendPrompt: onArtifactPrompt
                    )
                } else {
                    ErrorNotice(
                        message: ToolRendering.invalidArtifactMessage
                    )
                }
            case let .app(_, app):
                AppDeliverableCard(deliverable: app)
            }
        }
    }
}
