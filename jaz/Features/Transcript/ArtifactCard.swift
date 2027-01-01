import SwiftUI

private let artifactPreviewMinHeight: CGFloat = 80
private let artifactInlineMaxHeight: CGFloat = 520
private let artifactInlineInitialHeight: CGFloat = 200

struct ArtifactCard: View {
    @Environment(\.markdownFilePath) private var documentPath

    var artifact: ArtifactEvent
    var pending = false
    var executionError: String?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenURL: (URL) -> Void = { _ in }
    var onSendPrompt: (String) -> Void = { _ in }
    var findHighlight: TextFindHighlight?
    @State private var showPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: artifactIcon)
                    .font(.jazSystem(15, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(JazTheme.primarySoft))

                VStack(alignment: .leading, spacing: 3) {
                    Text(highlightedInlineText(
                        artifact.title.trimmed.isEmpty ? "Artifact" : artifact.title,
                        font: JazFont.ui(13, weight: .semibold),
                        color: JazTheme.ink,
                        findHighlight: findHighlight
                    ))
                        .lineLimit(2)
                    Text(highlightedInlineText(
                        metadata,
                        font: JazFont.mono(11),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                }
                Spacer(minLength: 8)
            }

            if let sourceFindSnippet {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.jazSystem(11, weight: .semibold))
                        .foregroundStyle(JazTheme.primary)
                        .padding(.top, 2)
                    Text(highlightedInlineText(
                        sourceFindSnippet,
                        font: JazFont.mono(11),
                        color: JazTheme.ink2,
                        findHighlight: findHighlight
                    ))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
                )
            }

            if let executionError, !executionError.trimmed.isEmpty {
                ArtifactErrorBanner(message: executionError, findHighlight: findHighlight)
            } else if pending {
                Text(highlightedInlineText(
                    artifact.loadingMessages?.first ?? "Rendering",
                    font: JazFont.mono(11),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))
                .liveShimmer()
                .padding(.horizontal, 10)
                .frame(minHeight: 40)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
            } else if ArtifactDocumentBuilder.isRenderable(artifact) {
                ArtifactInlinePreview(
                    artifact: artifact,
                    onOpenLink: { _ = openLink($0) },
                    onSendPrompt: onSendPrompt
                )
                Button {
                    showPreview = true
                } label: {
                    Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
            } else {
                ArtifactErrorBanner(message: "This artifact has no preview.")
            }
        }
        .frame(maxWidth: 680, alignment: .leading)
        .padding(12)
        .jazPanelBackground()
        .sheet(isPresented: $showPreview) {
            ArtifactPreviewSheet(
                artifact: artifact,
                onOpenLink: openLink,
                onSendPrompt: onSendPrompt,
                findHighlight: findHighlight
            )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Resolves links relative to the enclosing Markdown document (when present)
    /// or opens allowlisted external URLs. Returns `true` when navigating to a file.
    private func openLink(_ href: String) -> Bool {
        switch DocumentFileResolver.artifactLink(href, relativeTo: documentPath) {
        case let .file(reference):
            onOpenFileReference(reference)
            return true
        case let .web(url):
            onOpenURL(url)
            return false
        case nil:
            return false
        }
    }

    private var artifactIcon: String {
        artifact.artifactType == "html" ? "safari" : "sparkles.rectangle.stack"
    }

    private var metadata: String {
        let parts = [
            artifact.artifactType?.trimmed.isEmpty == false ? artifact.artifactType : nil,
            artifact.bytes.map(formatSize)
        ].compactMap { $0 }
        return parts.isEmpty ? "interactive artifact" : parts.joined(separator: " · ")
    }

    private var sourceFindSnippet: String? {
        guard let query = findHighlight?.matcher.text, !query.isEmpty else { return nil }
        return findSnippet(in: artifact.widgetCode, query: query, context: 72)
    }
}

private struct ArtifactPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.transcriptSessionID) private var sessionID

    var artifact: ArtifactEvent
    var onOpenLink: (String) -> Bool
    var onSendPrompt: (String) -> Void
    var findHighlight: TextFindHighlight?

    @State private var openedApp: String?

    var body: some View {
        NavigationStack {
            ArtifactPreview(
                artifact: artifact,
                onOpenLink: { href in
                    if onOpenLink(href) { dismiss() }
                },
                onSendPrompt: { text in
                    onSendPrompt(text)
                    dismiss()
                },
                findHighlight: findHighlight
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .semibold))
                        .frame(minHeight: 40)
                }
            }
            // The chat beneath cannot show an app over this sheet, so it opens here.
            .environment(\.openPublishedApp, OpenPublishedAppAction(sessionID: sessionID ?? "") { openedApp = $0 })
            .navigationDestination(item: $openedApp) { appID in
                PublishedAppView(appID: appID)
            }
        }
    }
}

struct ArtifactPreview: View {
    @Environment(\.transcriptSessionID) private var sessionID
    var artifact: ArtifactEvent
    var onOpenLink: (String) -> Void
    var onSendPrompt: (String) -> Void
    var findHighlight: TextFindHighlight?

    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if let error {
                ArtifactErrorBanner(message: error, findHighlight: findHighlight)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }

            ArtifactPage(
                artifact: artifact,
                error: $error,
                onOpenLink: onOpenLink,
                onSendPrompt: onSendPrompt
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(JazTheme.bg)
        .navigationTitle(artifact.title.trimmed.isEmpty ? "Artifact" : artifact.title)
        .navigationBarTitleDisplayMode(.inline)
        .savesAsApp(.artifact(artifact, sourceThreadID: sessionID))
    }
}

private struct ArtifactInlinePreview: View {
    var artifact: ArtifactEvent
    var onOpenLink: (String) -> Void
    var onSendPrompt: (String) -> Void

    @State private var height: CGFloat = artifactInlineInitialHeight
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            ArtifactPage(
                artifact: artifact,
                error: $error,
                scrollEnabled: false,
                contentInset: 0,
                onOpenLink: onOpenLink,
                onSendPrompt: onSendPrompt,
                onHeightChange: { nextHeight in
                    guard nextHeight > 0 else { return }
                    let clamped = clampArtifactHeight(nextHeight, maxHeight: artifactInlineMaxHeight)
                    if abs(height - clamped) > 1 {
                        withAnimation(.easeOut(duration: 0.16)) {
                            height = clamped
                        }
                    }
                }
            )
            .frame(height: height)

            if let error {
                Divider().overlay(JazTheme.border)
                ArtifactErrorBanner(message: error)
                    .padding(10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.bg)
        )
    }
}

/// An artifact's page: a card's own data never changes once it is shown.
private struct ArtifactPage: View {
    var artifact: ArtifactEvent
    @Binding var error: String?
    var scrollEnabled = true
    var contentInset: CGFloat = 14
    var onOpenLink: (String) -> Void
    var onSendPrompt: (String) -> Void
    var onHeightChange: (CGFloat) -> Void = { _ in }

    var body: some View {
        ArtifactWebView(
            code: artifact.widgetCode,
            error: $error,
            live: ArtifactLiveState(data: artifact.data?.text),
            scrollEnabled: scrollEnabled,
            contentInset: contentInset,
            actions: ArtifactActions(
                openLink: onOpenLink,
                sendPrompt: { text, _ in onSendPrompt(text) }
            ),
            onHeightChange: onHeightChange
        )
    }
}

private func clampArtifactHeight(_ height: CGFloat, maxHeight: CGFloat) -> CGFloat {
    guard height.isFinite else { return artifactPreviewMinHeight }
    return min(maxHeight, max(artifactPreviewMinHeight, height.rounded(.up)))
}

private struct ArtifactErrorBanner: View {
    var message: String
    var findHighlight: TextFindHighlight?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.jazSystem(12, weight: .semibold))
                .foregroundStyle(JazTheme.danger)
                .padding(.top, 1)
            Text(highlightedInlineText(
                message,
                font: JazFont.mono(11),
                color: JazTheme.danger,
                findHighlight: findHighlight
            ))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.dangerSoft)
        )
    }
}
