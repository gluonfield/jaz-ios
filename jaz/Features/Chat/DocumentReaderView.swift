import SwiftUI
import UIKit

struct DocumentReaderView: View {
    @Environment(ThreadContextStore.self) private var files
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 17

    var sessionID: String
    var reference: FileReference
    var onOpenFile: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    @State private var showsSource = false
    @State private var reloadVersion = 0

    private var key: String {
        files.fileKey(sessionID: sessionID, path: reference.path)
    }

    private var file: SessionFileRead? { files.sessionFiles[key] }

    private var isMarkdown: Bool {
        DocumentFileResolver.isMarkdown(file?.path ?? reference.path)
    }

    private var isPDF: Bool {
        DocumentFileResolver.isPDF(reference.path)
    }

    private var isOffice: Bool {
        DocumentFileResolver.isSpreadsheet(reference.path) || DocumentFileResolver.isWord(reference.path)
    }

    private var appBundle: AppBundleInput? {
        guard let file, file.binary != true, file.truncated != true, let content = file.content else { return nil }
        let path = file.path as NSString
        let ext = path.pathExtension.lowercased()
        guard isMarkdown || ["html", "htm", "svg"].contains(ext), !content.trimmed.isEmpty else { return nil }
        if isMarkdown {
            return .document(markdown: content, path: file.path, sourceThreadID: sessionID)
        }
        return AppBundleInput(
            sourceThreadID: sessionID.nilIfEmpty,
            sourceKey: file.path,
            title: path.lastPathComponent,
            kind: .artifact,
            entry: ext == "svg" ? "index.svg" : "index.html",
            html: content
        )
    }

    /// PDFs, spreadsheets and Word documents read their own untruncated bytes.
    private var readsOwnBytes: Bool {
        isPDF || isOffice
    }

    var body: some View {
        let bundle = appBundle
        Group {
            if isPDF {
                PDFDocumentReaderView(sessionID: sessionID, path: reference.path, page: reference.page, reloadVersion: reloadVersion)
                    .id(key)
            } else if isOffice {
                OfficeDocumentReaderView(sessionID: sessionID, reference: reference, reloadVersion: reloadVersion)
                    .id(key)
            } else if let file {
                if isMarkdown, !showsSource, file.binary != true {
                    ScrollViewReader { proxy in
                        ScrollView {
                            MarkdownText(
                                text: file.content ?? "",
                                fontSize: fontSize,
                                findHighlight: reference.text.map { TextFindHighlight(query: $0, active: false) },
                                onOpenFileReference: openLinkedFile,
                                onOpenWebURL: openDocumentURL
                            )
                            .environment(\.readsFullMarkdown, true)
                            .environment(\.markdownFilePath, file.path)
                            .environment(\.markdownArtifactMode, .live)
                            .environment(\.markdownOpenAnchor, { proxy.scrollTo($0, anchor: .top) })
                            .padding(.horizontal, 22)
                            .padding(.vertical, 24)
                            .frame(maxWidth: 760, alignment: .leading)
                            .frame(maxWidth: .infinity)

                            if file.truncated == true {
                                Label("This document is too large to load in full.", systemImage: "exclamationmark.circle")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .padding()
                            }
                        }
                    }
                    .accessibilityIdentifier("document-reader")
                } else if !showsSource, let markup = bundle?.html {
                    MarkupFilePreview(markup: markup, svg: bundle?.entry == "index.svg")
                        .id(key)
                } else {
                    SourceFileView(file: file, highlightLine: reference.line)
                        .accessibilityIdentifier("document-source")
                }
            } else if let error = files.fileErrors[key] {
                ContentUnavailableView {
                    Label("Couldn’t open file", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again", action: reload)
                }
            } else {
                ScrollView {
                    SkeletonRows(count: 8)
                        .padding(22)
                }
                .accessibilityLabel("Loading document")
            }
        }
        .background(JazTheme.bg)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if file != nil, let error = files.fileErrors[key] {
                ErrorNotice(message: "Couldn’t reload this file. \(error)")
                    .padding(16)
                    .background(JazTheme.surface)
            }
        }
        .navigationTitle((reference.path as NSString).lastPathComponent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if isMarkdown || bundle?.html != nil {
                        Button {
                            showsSource.toggle()
                        } label: {
                            Label(showsSource ? "Read document" : "View source", systemImage: showsSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    Button("Reload", systemImage: "arrow.clockwise", action: reload)
                    Button("Copy path", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = file?.path ?? reference.path
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Document actions")
            }
        }
        .savesAsApp(bundle)
        .task(id: reference) {
            showsSource = reference.line != nil
            guard !readsOwnBytes else { return }
            await files.loadFile(sessionID: sessionID, path: reference.path, force: true)
        }
    }

    private func reload() {
        if readsOwnBytes {
            reloadVersion += 1
        } else {
            Task { await files.loadFile(sessionID: sessionID, path: reference.path, force: true) }
        }
    }

    private func openLinkedFile(_ linked: FileReference) {
        onOpenFile(DocumentFileResolver.resolve(linked, relativeTo: file?.path ?? reference.path))
    }

    private func openDocumentURL(_ url: URL) {
        if let linked = DocumentFileResolver.reference(from: url, relativeTo: file?.path ?? reference.path) {
            onOpenFile(linked)
        } else {
            onOpenWebURL(url)
        }
    }
}

private struct MarkupFilePreview: View {
    let markup: String
    let svg: Bool
    @State private var error: String?

    var body: some View {
        let code = svg
            ? #"<img style="width:100%;height:100vh;object-fit:contain" src="data:image/svg+xml;base64,\#(Data(markup.utf8).base64EncodedString())">"#
            : markup
        ArtifactWebView(code: code, error: $error, contentInset: 0)
            .safeAreaInset(edge: .top) {
                if let error { ErrorNotice(message: error) }
            }
    }
}
