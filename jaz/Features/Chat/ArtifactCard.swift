// Artifact rendering: the inline artifact card plus its preview sheet,
// inline web preview, source view and error banner. Extracted from the
// former TranscriptComponents grab-bag.

import SwiftUI
import WebKit

private let artifactPreviewMinHeight: CGFloat = 180
private let artifactInlineMaxHeight: CGFloat = 520
private let artifactSheetInitialHeight: CGFloat = 320

struct ArtifactCard: View {
    var artifact: ArtifactEvent
    var pending = false
    var executionError: String?
    var onOpenURL: (URL) -> Void = { _ in }
    var onSendPrompt: (String) -> Void = { _ in }
    var findHighlight: TextFindHighlight?
    @State private var showPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: artifactIcon)
                    .font(.system(size: 15, weight: .semibold))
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
                        .font(.system(size: 11, weight: .semibold))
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
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(JazTheme.running)
                    Text(highlightedInlineText(
                        artifact.loadingMessages?.first ?? "Rendering",
                        font: JazFont.mono(11),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 40)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
            } else if ArtifactDocumentBuilder.isRenderable(artifact) {
                ArtifactInlinePreview(
                    artifact: artifact,
                    onOpenURL: onOpenURL,
                    onSendPrompt: onSendPrompt
                )
            }

            HStack(spacing: 8) {
                Button {
                    showPreview = true
                } label: {
                    Label(previewLabel, systemImage: previewIcon)
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(pending)
                .opacity(pending ? 0.55 : 1)

                if !ArtifactDocumentBuilder.isRenderable(artifact) {
                    Text(highlightedInlineText(
                        "Source only",
                        font: JazFont.mono(11),
                        color: JazTheme.warning,
                        findHighlight: findHighlight
                    ))
                }
            }
        }
        .padding(12)
        .jazPanelBackground()
        .sheet(isPresented: $showPreview) {
            ArtifactPreviewSheet(
                artifact: artifact,
                initialTab: shouldOpenSource ? .source : .preview,
                onOpenURL: onOpenURL,
                onSendPrompt: onSendPrompt,
                findHighlight: findHighlight
            )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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

    private var shouldOpenSource: Bool {
        executionError?.trimmed.isEmpty == false || !ArtifactDocumentBuilder.isRenderable(artifact)
    }

    private var sourceFindSnippet: String? {
        guard let query = findHighlight?.normalizedQuery, !query.isEmpty else { return nil }
        return findSnippet(in: artifact.widgetCode, query: query, context: 72)
    }

    private var previewLabel: String {
        shouldOpenSource ? "Source" : "Preview"
    }

    private var previewIcon: String {
        shouldOpenSource ? "doc.text" : "rectangle.on.rectangle"
    }
}

private enum ArtifactPreviewTab: String, CaseIterable, Identifiable {
    case preview
    case source

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preview: "Preview"
        case .source: "Source"
        }
    }
}

private struct ArtifactPreviewSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(ToastStore.self) private var toastStore

    var artifact: ArtifactEvent
    var onOpenURL: (URL) -> Void
    var onSendPrompt: (String) -> Void
    var findHighlight: TextFindHighlight?

    @State private var tab: ArtifactPreviewTab
    @State private var error: String?

    init(
        artifact: ArtifactEvent,
        initialTab: ArtifactPreviewTab = .preview,
        onOpenURL: @escaping (URL) -> Void = { _ in },
        onSendPrompt: @escaping (String) -> Void = { _ in },
        findHighlight: TextFindHighlight? = nil
    ) {
        self.artifact = artifact
        self.onOpenURL = onOpenURL
        self.onSendPrompt = onSendPrompt
        self.findHighlight = findHighlight
        self._tab = State(initialValue: initialTab)
    }

    private var renderable: Bool {
        ArtifactDocumentBuilder.isRenderable(artifact)
    }

    private var document: String {
        ArtifactDocumentBuilder.document(for: artifact, colorScheme: colorScheme)
    }

    private var sourceText: String {
        artifact.widgetCode.trimmed.isEmpty ? "No artifact source." : artifact.widgetCode
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Artifact view", selection: $tab) {
                    ForEach(ArtifactPreviewTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().overlay(JazTheme.border)

                if let error, tab == .preview {
                    ArtifactErrorBanner(message: error, findHighlight: findHighlight)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }

                Group {
                    if tab == .preview, renderable {
                        ArtifactWebView(
                            document: document,
                            error: $error,
                            onOpenURL: onOpenURL,
                            onSendPrompt: { text in
                                onSendPrompt(text)
                                dismiss()
                            }
                        )
                    } else {
                        ArtifactSourceView(source: artifact.widgetCode, findHighlight: findHighlight)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(JazTheme.bg)
            .navigationTitle(artifact.title.trimmed.isEmpty ? "Artifact" : artifact.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            UIPasteboard.general.string = sourceText
                            toastStore.show("Copied artifact source", style: .success)
                        } label: {
                            Label("Copy source", systemImage: "doc.on.doc")
                        }

                        ShareLink(item: sourceText) {
                            Label("Share source", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(JazTheme.ink2)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Artifact actions")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .semibold))
                        .frame(minHeight: 40)
                }
            }
            .onChange(of: renderable) { _, next in
                if !next { tab = .source }
            }
            .onAppear {
                if !renderable { tab = .source }
            }
        }
    }
}

private struct ArtifactInlinePreview: View {
    @Environment(\.colorScheme) private var colorScheme

    var artifact: ArtifactEvent
    var onOpenURL: (URL) -> Void
    var onSendPrompt: (String) -> Void

    @State private var height: CGFloat = artifactSheetInitialHeight
    @State private var error: String?

    private var document: String {
        ArtifactDocumentBuilder.document(for: artifact, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            ArtifactWebView(
                document: document,
                error: $error,
                scrollEnabled: false,
                contentInset: 0,
                onOpenURL: onOpenURL,
                onSendPrompt: onSendPrompt,
                onHeightChange: { nextHeight in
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

private struct ArtifactWebView: UIViewRepresentable {
    var document: String
    @Binding var error: String?
    var scrollEnabled = true
    var contentInset: CGFloat = 14
    var onOpenURL: (URL) -> Void
    var onSendPrompt: (String) -> Void
    var onHeightChange: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            error: $error,
            onOpenURL: onOpenURL,
            onSendPrompt: onSendPrompt,
            onHeightChange: onHeightChange
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "jazArtifact")

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.contentInset = UIEdgeInsets(
            top: contentInset,
            left: contentInset,
            bottom: contentInset,
            right: contentInset
        )
        context.coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: URL(string: "https://artifact.local/"))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onOpenURL = onOpenURL
        context.coordinator.onSendPrompt = onSendPrompt
        context.coordinator.onHeightChange = onHeightChange
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.contentInset = UIEdgeInsets(
            top: contentInset,
            left: contentInset,
            bottom: contentInset,
            right: contentInset
        )
        if context.coordinator.loadedDocument != document {
            context.coordinator.loadedDocument = document
            error = nil
            webView.loadHTMLString(document, baseURL: URL(string: "https://artifact.local/"))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "jazArtifact")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        @Binding var error: String?
        var onOpenURL: (URL) -> Void
        var onSendPrompt: (String) -> Void
        var onHeightChange: (CGFloat) -> Void
        var loadedDocument = ""

        init(
            error: Binding<String?>,
            onOpenURL: @escaping (URL) -> Void,
            onSendPrompt: @escaping (String) -> Void,
            onHeightChange: @escaping (CGFloat) -> Void
        ) {
            self._error = error
            self.onOpenURL = onOpenURL
            self.onSendPrompt = onSendPrompt
            self.onHeightChange = onHeightChange
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String
            else { return }

            switch type {
            case "jaz:artifact-height":
                if let height = body["height"] as? CGFloat {
                    onHeightChange(height)
                } else if let height = body["height"] as? Double {
                    onHeightChange(CGFloat(height))
                } else if let height = body["height"] as? Int {
                    onHeightChange(CGFloat(height))
                }
            case "jaz:artifact-error":
                error = body["message"] as? String ?? "Artifact error"
            case "jaz:artifact-link":
                guard let href = body["href"] as? String,
                      let url = URL(string: href)
                else { return }
                onOpenURL(url)
            case "jaz:artifact-send-prompt":
                let text = (body["text"] as? String)?.trimmed ?? ""
                guard !text.isEmpty else { return }
                onSendPrompt(text)
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }
    }
}

private func clampArtifactHeight(_ height: CGFloat, maxHeight: CGFloat) -> CGFloat {
    guard height.isFinite else { return artifactPreviewMinHeight }
    return min(maxHeight, max(artifactPreviewMinHeight, height.rounded(.up)))
}

private struct ArtifactSourceView: View {
    var source: String
    var findHighlight: TextFindHighlight?

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(renderedSource)
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(JazTheme.bg)
    }

    private var renderedSource: AttributedString {
        let text = source.trimmed.isEmpty ? "No artifact source." : source
        var attributed = AttributedString(text)
        attributed.font = JazFont.mono(12)
        attributed.foregroundColor = source.trimmed.isEmpty ? JazTheme.ink3 : JazTheme.ink2
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }
}

private struct ArtifactErrorBanner: View {
    var message: String
    var findHighlight: TextFindHighlight?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .semibold))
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
