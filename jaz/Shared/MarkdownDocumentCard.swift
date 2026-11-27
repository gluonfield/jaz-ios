import SwiftUI

/// A document an agent linked on its own line, previewed in the transcript and opened in the reader.
struct MarkdownDocumentCard: View {
    @Environment(ThreadContextStore.self) private var files

    var sessionID: String
    var link: MarkdownDocumentLink
    var onOpen: (FileReference) -> Void

    private var key: String {
        files.fileKey(sessionID: sessionID, path: link.reference.path)
    }

    private var file: SessionFileRead? {
        files.sessionFiles[key]
    }

    private var content: String {
        file?.binary == true ? "" : file?.content ?? ""
    }

    private var previewText: String {
        DocumentFileResolver.documentPreview(content).trimmed
    }

    private var title: String {
        let heading = content.split(whereSeparator: \.isNewline).first { $0.hasPrefix("# ") }
        if let heading {
            return heading.dropFirst(2).trimmingCharacters(in: .whitespaces)
        }
        return link.label.isEmpty ? (link.reference.path as NSString).lastPathComponent : link.label
    }

    private var status: String {
        if file == nil, files.fileErrors[key] == nil {
            return "Loading document…"
        }
        if file == nil || file?.binary == true {
            return "Preview unavailable. Open the document to try again."
        }
        return content.trimmed.isEmpty ? "Empty document." : title
    }

    var body: some View {
        Button {
            onOpen(link.reference)
        } label: {
            preview
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: 240, alignment: .topLeading)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.75), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .jazPanelBackground()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(title)")
        .accessibilityIdentifier("markdown-document-card")
        .task(id: key) {
            await files.loadFile(sessionID: sessionID, path: link.reference.path, force: true)
        }
    }

    @ViewBuilder
    private var preview: some View {
        if previewText.isEmpty {
            Text(status)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
        } else {
            MarkdownText(text: previewText, fontSize: 12)
                .environment(\.markdownFilePath, file?.path ?? link.reference.path)
                .environment(\.markdownArtifactMode, .preview)
        }
    }
}
