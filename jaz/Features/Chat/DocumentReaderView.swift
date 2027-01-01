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

    private var path: String { file?.path ?? reference.path }

    var body: some View {
        let kind = DocumentFileResolver.format(path)
        let text = file?.completeText
        let markup = kind.isMarkup ? text : nil
        Group {
            if kind == .image {
                FileBytesReader(sessionID: sessionID, path: reference.path, reloadVersion: reloadVersion, kind: "image", read: { file in
                    guard let image = await TranscriptImageStore.decode(file.data) else {
                        throw APIError.decoding("This file is not a readable image.")
                    }
                    return image
                }) { image, _ in
                    ZoomableImageScrollView(image: image)
                }
                .id(key)
            } else if kind == .pdf {
                PDFDocumentReaderView(sessionID: sessionID, path: reference.path, page: reference.page, reloadVersion: reloadVersion)
                    .id(key)
            } else if kind.readsOwnBytes {
                OfficeDocumentReaderView(sessionID: sessionID, reference: reference, reloadVersion: reloadVersion)
                    .id(reference)
                    .id(key)
            } else if let file {
                if kind == .markdown, !showsSource, file.binary != true {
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
                } else if !showsSource, let markup {
                    MarkupFilePreview(markup: markup, svg: kind == .svg)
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
                    if kind == .markdown || (kind == .svg && markup != nil) {
                        Button {
                            showsSource.toggle()
                        } label: {
                            Label(showsSource ? "Read document" : "View source", systemImage: showsSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    Button("Reload", systemImage: "arrow.clockwise", action: reload)
                    Button("Copy path", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = path
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Document actions")
            }
        }
        .savesAsApp(kind.bundle(text: text, path: path, sessionID: sessionID))
        .task(id: reference) {
            showsSource = kind != .html && reference.line != nil
            guard !kind.readsOwnBytes else { return }
            await files.loadFile(sessionID: sessionID, path: reference.path, force: true)
        }
    }

    private func reload() {
        if DocumentFileResolver.format(path).readsOwnBytes {
            reloadVersion += 1
        } else {
            Task { await files.loadFile(sessionID: sessionID, path: reference.path, force: true) }
        }
    }

    private func openLinkedFile(_ linked: FileReference) {
        onOpenFile(DocumentFileResolver.resolve(linked, relativeTo: path))
    }

    private func openDocumentURL(_ url: URL) {
        if let linked = DocumentFileResolver.reference(from: url, relativeTo: path) {
            onOpenFile(linked)
        } else {
            onOpenWebURL(url)
        }
    }
}

private extension SessionFileRead {
    var completeText: String? {
        guard binary != true, truncated != true, let content, content.contains(where: { !$0.isWhitespace }) else { return nil }
        return content
    }
}

private extension DocumentFileResolver.Format {
    func bundle(text: String?, path: String, sessionID: String) -> AppBundleInput? {
        guard let text else { return nil }
        if self == .markdown {
            return .document(markdown: text, path: path, sourceThreadID: sessionID)
        }
        guard isMarkup else { return nil }
        return AppBundleInput(
            sourceThreadID: sessionID.nilIfEmpty,
            sourceKey: path,
            title: (path as NSString).lastPathComponent,
            kind: .artifact,
            entry: self == .svg ? "index.svg" : "index.html",
            html: text
        )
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
