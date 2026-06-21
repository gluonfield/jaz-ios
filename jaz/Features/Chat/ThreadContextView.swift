import SwiftUI
import UIKit
import WebKit

struct ThreadContextView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThreadContextStore.self) private var contextStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(StreamCoordinator.self) private var streams
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var sessionID: String
    var initialFileReference: FileReference?
    var initialPreviewURL: URL?

    @State private var tab: ThreadContextTab = .overview
    @State private var expandedDiffs: Set<String> = []
    @State private var fileDraft = ""
    @State private var selectedFilePath = ""
    @State private var highlightLine: Int?
    @State private var fileInputError: String?
    @State private var previewDraft = ""
    @State private var previewURL: URL?
    @State private var previewError: String?
    @State private var previewLoading = false
    @State private var previewCanGoBack = false
    @State private var previewCanGoForward = false
    @State private var previewCommand: PreviewWebCommand?
    @State private var manageBusy = false
    @State private var pinBusy = false
    @State private var manageError: String?
    @FocusState private var fileFocused: Bool
    @FocusState private var previewFocused: Bool

    private var session: JazSession? {
        sessionStore.details[sessionID]?.session ?? sessionStore.sessions.first { $0.id == sessionID }
    }

    private var repoInfo: RepoInfo? {
        contextStore.repoInfo[sessionID]
    }

    private var changes: RepoChanges? {
        contextStore.repoChanges[sessionID]
    }

    private var running: Bool {
        streams.isStreaming(sessionID: sessionID) || session?.status == "running"
    }

    private var progressSurface: PlanSurface? {
        guard let detail = sessionStore.details[sessionID] else { return nil }
        return TimelineBuilder.latestProgressSurface(
            events: detail.events,
            ownSnapshot: detail.ownACPSnapshot,
            childSnapshots: detail.acpChildren,
            liveEvents: streams.events(for: sessionID),
            sessionID: sessionID
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Thread context", selection: $tab) {
                    ForEach(ThreadContextTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().overlay(JazTheme.border)

                Group {
                    switch tab {
                    case .overview:
                        overview
                    case .changes:
                        changesView
                    case .terminal:
                        TerminalContextView(sessionID: sessionID)
                    case .preview:
                        previewView
                    case .file:
                        fileView
                    }
                }
            }
            .background(JazTheme.bg)
            .navigationTitle("Thread context")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .semibold))
                }
            }
        }
        .task(id: sessionID) {
            await contextStore.loadRepoContext(sessionID: sessionID)
            if let initialPreviewURL {
                openPreview(initialPreviewURL)
            } else if let initialFileReference {
                openFile(initialFileReference)
            }
        }
        .onChange(of: sessionID) { _, _ in
            expandedDiffs = []
            fileDraft = ""
            selectedFilePath = ""
            highlightLine = nil
            fileInputError = nil
            previewDraft = ""
            previewURL = nil
            previewError = nil
            previewLoading = false
            previewCanGoBack = false
            previewCanGoForward = false
            previewCommand = nil
            manageBusy = false
            pinBusy = false
            manageError = nil
            tab = .overview
        }
        .onChange(of: initialFileReference) { _, reference in
            guard let reference else { return }
            openFile(reference)
        }
        .onChange(of: initialPreviewURL) { _, url in
            guard let url else { return }
            openPreview(url)
        }
    }

    private var overview: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let progressSurface {
                    ThreadProgressSection(progress: progressSurface, working: running)
                }

                if let session {
                    RuntimeSection(
                        session: session,
                        acpState: sessionStore.details[sessionID]?.acpState,
                        acpModes: sessionStore.details[sessionID]?.acpModes
                    )
                    if let usage = session.usage, UsageSummary.hasData(usage) {
                        UsageSection(session: session, usage: usage)
                    }
                }

                RepoOverviewSection(
                    session: session,
                    repo: repoInfo,
                    changes: changes,
                    loading: contextStore.loadingRepo.contains(sessionID),
                    error: contextStore.repoErrors[sessionID],
                    actionBusy: contextStore.repoActionBusy[sessionID],
                    actionError: contextStore.repoActionErrors[sessionID],
                    actionMessage: contextStore.repoActionMessages[sessionID],
                    refresh: {
                        Task { await contextStore.loadRepoContext(sessionID: sessionID, force: true) }
                    },
                    showChanges: { tab = .changes },
                    runAction: runRepoAction,
                    openURL: { openURL($0) }
                )
                if let session {
                    ThreadManageSection(
                        session: session,
                        archiveBusy: manageBusy,
                        pinBusy: pinBusy,
                        error: manageError,
                        togglePinned: togglePinCurrentThread,
                        archive: archiveCurrentThread,
                        unarchive: unarchiveCurrentThread
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var changesView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if contextStore.loadingRepo.contains(sessionID), changes == nil {
                    SkeletonRows(count: 5)
                } else if let changes {
                    if changes.files.isEmpty {
                        EmptyContextState(
                            systemImage: "checkmark.circle",
                            title: "No code changes",
                            message: "This thread has no working tree changes to inspect."
                        )
                    } else {
                        ChangesSummary(changes: changes)
                        ForEach(changes.files) { file in
                            DiffFileDisclosure(
                                sessionID: sessionID,
                                file: file,
                                base: changes.base,
                                expanded: expandedDiffs.contains(diffKey(for: file, base: changes.base)),
                                toggle: { toggleDiff(file, base: changes.base) },
                                openFile: { openFile(file.path) }
                            )
                        }
                    }
                } else if let error = contextStore.repoErrors[sessionID] {
                    ErrorNotice(message: error)
                } else {
                    EmptyContextState(
                        systemImage: "folder.badge.questionmark",
                        title: "No repository data",
                        message: "Repository context is unavailable for this thread."
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await contextStore.loadRepoContext(sessionID: sessionID, force: true)
        }
    }

    private var fileView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink3)
                    TextField("Path or path:line", text: $fileDraft)
                        .font(JazFont.mono(13))
                        .textFieldStyle(.plain)
                        .focused($fileFocused)
                        .submitLabel(.done)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { submitFileDraft() }
                    Button("Open") {
                        submitFileDraft()
                    }
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(fileDraft.trimmed.isEmpty ? JazTheme.surface3 : JazTheme.primary))
                    .disabled(fileDraft.trimmed.isEmpty)
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .strokeBorder(fileFocused ? JazTheme.primary : JazTheme.border, lineWidth: 0.7)
                )

                if let fileInputError {
                    Text(fileInputError)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.danger)
                }
            }
            .padding(16)

            Divider().overlay(JazTheme.border)

            fileContent
        }
    }

    private var previewView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    previewToolbarButton(systemImage: "chevron.left", enabled: previewCanGoBack) {
                        previewCommand = PreviewWebCommand(action: .back)
                    }
                    previewToolbarButton(systemImage: "chevron.right", enabled: previewCanGoForward) {
                        previewCommand = PreviewWebCommand(action: .forward)
                    }
                    previewToolbarButton(systemImage: previewLoading ? "stop.circle" : "arrow.clockwise", enabled: previewURL != nil) {
                        previewCommand = PreviewWebCommand(action: previewLoading ? .stop : .reload)
                    }

                    HStack(spacing: 7) {
                        Image(systemName: "globe")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                        TextField("http://localhost:3000", text: $previewDraft)
                            .font(JazFont.mono(12))
                            .textFieldStyle(.plain)
                            .focused($previewFocused)
                            .submitLabel(.go)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onSubmit { openPreviewDraft() }
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 40)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                            .fill(JazTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                            .strokeBorder(previewFocused ? JazTheme.primary : JazTheme.border, lineWidth: 0.7)
                    )

                    Button {
                        openPreviewDraft()
                    } label: {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(JazTheme.onPrimary)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(previewDraft.trimmed.isEmpty ? JazTheme.surface3 : JazTheme.primary))
                    }
                    .buttonStyle(.plain)
                    .disabled(previewDraft.trimmed.isEmpty)
                    .accessibilityLabel("Open preview URL")

                    Button {
                        if let previewURL {
                            openURL(previewURL)
                        }
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(previewURL == nil ? JazTheme.ink3.opacity(0.55) : JazTheme.ink2)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(previewURL == nil ? JazTheme.surface2.opacity(0.45) : JazTheme.surface))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(previewURL == nil)
                    .accessibilityLabel("Open preview in browser")
                }

                if !previewSuggestions.isEmpty, previewURL == nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(previewSuggestions, id: \.absoluteString) { url in
                                Button {
                                    openPreview(url)
                                } label: {
                                    Label(previewSuggestionLabel(url), systemImage: "link")
                                        .font(JazFont.ui(12, weight: .medium))
                                        .foregroundStyle(JazTheme.primary)
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 40)
                                        .background(Capsule().fill(JazTheme.primarySoft))
                                }
                                .buttonStyle(PressableButtonStyle())
                                .accessibilityLabel("Open \(previewSuggestionLabel(url)) in preview")
                            }
                        }
                    }
                }

                if let previewError {
                    Text(previewError)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)

            Divider().overlay(JazTheme.border)

            ZStack {
                if let previewURL {
                    PreviewWebView(
                        url: previewURL,
                        command: previewCommand,
                        loading: $previewLoading,
                        error: $previewError,
                        canGoBack: $previewCanGoBack,
                        canGoForward: $previewCanGoForward,
                        currentURL: Binding(
                            get: { previewDraft },
                            set: { previewDraft = $0 }
                        )
                    )
                    .background(JazTheme.bg)
                } else {
                    EmptyContextState(
                        systemImage: "globe",
                        title: "Open a preview",
                        message: "Enter an http or https URL, or choose a link found in this thread."
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if previewLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.regular)
                            .tint(JazTheme.primary)
                        Text("Loading preview")
                            .font(JazFont.mono(12))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                            .fill(JazTheme.surface)
                            .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var fileContent: some View {
        let key = contextStore.fileKey(sessionID: sessionID, path: selectedFilePath)
        if selectedFilePath.trimmed.isEmpty {
            EmptyContextState(
                systemImage: "doc.text",
                title: "Open a file",
                message: "Enter an absolute path or choose a changed file from the Changes tab."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if contextStore.loadingFiles.contains(key) {
            ScrollView {
                SkeletonRows(count: 8)
                    .padding(16)
            }
        } else if let error = contextStore.fileErrors[key] {
            ScrollView {
                ErrorNotice(message: error)
                    .padding(16)
            }
        } else if let file = contextStore.sessionFiles[key] {
            FilePreview(file: file, highlightLine: highlightLine)
        } else {
            EmptyContextState(
                systemImage: "doc.text.magnifyingglass",
                title: "File not loaded",
                message: "Open the path to preview it here."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func toggleDiff(_ file: RepoFileChange, base: String?) {
        let key = diffKey(for: file, base: base)
        if expandedDiffs.contains(key) {
            withAnimation(.easeOut(duration: 0.16)) {
                _ = expandedDiffs.remove(key)
            }
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                _ = expandedDiffs.insert(key)
            }
            Task {
                await contextStore.loadDiff(sessionID: sessionID, file: file, base: base)
            }
        }
    }

    private func diffKey(for file: RepoFileChange, base: String?) -> String {
        contextStore.diffKey(sessionID: sessionID, file: file, base: base)
    }

    private func openFile(_ path: String) {
        openFile(FileReference(path: path, line: nil))
    }

    private func openFile(_ reference: FileReference) {
        fileDraft = reference.display
        selectedFilePath = reference.path
        highlightLine = reference.line
        fileInputError = nil
        tab = .file
        Task {
            await contextStore.loadFile(sessionID: sessionID, path: reference.path)
        }
    }

    private func submitFileDraft() {
        guard let parsed = FileReferenceParser.parseLoose(fileDraft), !parsed.path.isEmpty else {
            fileInputError = "Enter a file path."
            return
        }
        fileInputError = nil
        selectedFilePath = parsed.path
        highlightLine = parsed.line
        Task {
            await contextStore.loadFile(sessionID: sessionID, path: parsed.path)
        }
    }

    private var previewSuggestions: [URL] {
        guard let detail = sessionStore.details[sessionID] else { return [] }
        var seen = Set<String>()
        var urls: [URL] = []
        func appendURLs(from text: String?) {
            for url in PreviewURLParser.urls(in: text ?? "") {
                let key = url.absoluteString
                if seen.insert(key).inserted {
                    urls.append(url)
                }
                if urls.count >= 8 { return }
            }
        }

        for message in detail.messages.suffix(120).reversed() {
            appendURLs(from: message.content)
            appendURLs(from: message.blocks.compactMap(\.text).joined(separator: " "))
            if urls.count >= 8 { break }
        }
        if urls.count < 8 {
            for event in detail.events.suffix(300).reversed() {
                appendURLs(from: event.content)
                appendURLs(from: event.acp?.assistant)
                appendURLs(from: event.acp?.thought)
                if urls.count >= 8 { break }
            }
        }
        return urls
    }

    private func openPreviewDraft() {
        guard let url = PreviewURLParser.normalized(previewDraft) else {
            previewError = "Enter an http or https URL."
            return
        }
        openPreview(url)
    }

    private func openPreview(_ url: URL) {
        previewURL = url
        previewDraft = url.absoluteString
        previewError = nil
        tab = .preview
    }

    private func previewSuggestionLabel(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        let path = url.path == "/" ? "" : url.path
        let label = "\(host)\(path)"
        return label.count > 36 ? "\(label.prefix(33))..." : label
    }

    private func previewToolbarButton(systemImage: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(enabled ? JazTheme.ink2 : JazTheme.ink3.opacity(0.55))
                .frame(width: 40, height: 40)
                .background(Circle().fill(enabled ? JazTheme.surface : JazTheme.surface2.opacity(0.45)))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!enabled)
    }

    private func runRepoAction(_ action: RepoActionKind) {
        Task {
            let result = await contextStore.runRepoAction(action, sessionID: sessionID)
            if result?.moved == true {
                await sessionStore.loadThread(id: sessionID, force: true)
            }
            if let url = result?.externalURL {
                openURL(url)
            }
        }
    }

    private func archiveCurrentThread() {
        guard !manageBusy, !pinBusy else { return }
        manageBusy = true
        manageError = nil
        Task {
            let error = await sessionStore.archive(sessionID: sessionID)
            manageBusy = false
            if let error {
                manageError = error
            } else {
                dismiss()
                navigation.showNewChat()
            }
        }
    }

    private func unarchiveCurrentThread() {
        guard !manageBusy, !pinBusy else { return }
        manageBusy = true
        manageError = nil
        Task {
            let error = await sessionStore.unarchive(sessionID: sessionID)
            manageBusy = false
            if let error {
                manageError = error
            }
        }
    }

    private func togglePinCurrentThread() {
        guard !manageBusy, !pinBusy, let session else { return }
        pinBusy = true
        manageError = nil
        Task {
            let error = await sessionStore.setPinned(sessionID: sessionID, pinned: !(session.pinned == true))
            pinBusy = false
            if let error {
                manageError = error
            }
        }
    }
}

private enum ThreadContextTab: String, CaseIterable, Identifiable {
    case overview
    case changes
    case terminal
    case preview
    case file

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .changes: "Changes"
        case .terminal: "Terminal"
        case .preview: "Preview"
        case .file: "File"
        }
    }
}

private enum PreviewWebAction {
    case back
    case forward
    case reload
    case stop
}

private struct PreviewWebCommand: Equatable {
    var id = UUID()
    var action: PreviewWebAction
}

private enum PreviewURLParser {
    private static let urlPattern = #"https?://[^\s<>\]\)\}"']+"#

    static func urls(in text: String) -> [URL] {
        guard !text.isEmpty,
              let regex = try? NSRegularExpression(pattern: urlPattern)
        else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return normalized(String(text[range]))
        }
    }

    static func normalized(_ value: String) -> URL? {
        var text = value.trimmed
        guard !text.isEmpty else { return nil }
        while let last = text.last, ".,);]}".contains(last) {
            text.removeLast()
        }
        if !text.localizedCaseInsensitiveContains("://") {
            if text.hasPrefix("localhost") ||
                text.hasPrefix("127.") ||
                text.hasPrefix("[::1]") ||
                text.hasPrefix("::1") {
                text = "http://\(text)"
            } else {
                text = "https://\(text)"
            }
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host?.isEmpty == false
        else { return nil }
        return url
    }
}

private struct PreviewWebView: UIViewRepresentable {
    var url: URL
    var command: PreviewWebCommand?
    @Binding var loading: Bool
    @Binding var error: String?
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var currentURL: String

    func makeCoordinator() -> Coordinator {
        Coordinator(
            loading: $loading,
            error: $error,
            canGoBack: $canGoBack,
            canGoForward: $canGoForward,
            currentURL: $currentURL
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.backgroundColor = UIColor(JazTheme.bg)
        context.coordinator.loadedURL = url
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            error = nil
            webView.load(URLRequest(url: url))
        }
        guard let command,
              context.coordinator.lastCommandID != command.id
        else { return }
        context.coordinator.lastCommandID = command.id
        switch command.action {
        case .back:
            if webView.canGoBack { webView.goBack() }
        case .forward:
            if webView.canGoForward { webView.goForward() }
        case .reload:
            webView.reload()
        case .stop:
            webView.stopLoading()
            loading = false
        }
        context.coordinator.syncState(webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var loading: Bool
        @Binding var error: String?
        @Binding var canGoBack: Bool
        @Binding var canGoForward: Bool
        @Binding var currentURL: String

        var loadedURL: URL?
        var lastCommandID: UUID?

        init(
            loading: Binding<Bool>,
            error: Binding<String?>,
            canGoBack: Binding<Bool>,
            canGoForward: Binding<Bool>,
            currentURL: Binding<String>
        ) {
            self._loading = loading
            self._error = error
            self._canGoBack = canGoBack
            self._canGoForward = canGoForward
            self._currentURL = currentURL
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            loading = true
            error = nil
            syncState(webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loading = false
            syncState(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finishWithError(error, webView: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finishWithError(error, webView: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func syncState(_ webView: WKWebView) {
            canGoBack = webView.canGoBack
            canGoForward = webView.canGoForward
            if let url = webView.url?.absoluteString, !url.isEmpty {
                currentURL = url
            }
        }

        private func finishWithError(_ error: Error, webView: WKWebView) {
            loading = false
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                syncState(webView)
                return
            }
            self.error = error.localizedDescription
            syncState(webView)
        }
    }
}

private struct ThreadProgressSection: View {
    var progress: PlanSurface
    var working: Bool

    @State private var expanded = true

    private var states: [PlanStepState?] {
        progress.entries.map { SessionEventLogic.planStepState($0) }
    }

    private var showsStepState: Bool {
        states.contains { $0 != nil }
    }

    private var completedCount: Int {
        states.filter { $0 == .completed }.count
    }

    var body: some View {
        ContextSection(title: progress.title, systemImage: "checklist") {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        expanded.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(progressHeader)
                            .font(JazFont.ui(12, weight: .medium))
                            .foregroundStyle(JazTheme.ink2)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if showsStepState {
                            Text("\(completedCount)/\(progress.entries.count)")
                                .font(JazFont.mono(11, weight: .medium))
                                .foregroundStyle(JazTheme.ink3)
                                .monospacedDigit()
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(JazTheme.ink3)
                            .rotationEffect(.degrees(expanded ? 0 : -90))
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Hide progress" : "Show progress")

                if expanded {
                    if let explanation = progress.explanation, !explanation.trimmed.isEmpty {
                        Text(explanation)
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.ink3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(progress.entries.enumerated()), id: \.offset) { index, entry in
                            ThreadProgressRow(
                                entry: entry,
                                state: states[index],
                                showsState: showsStepState,
                                strikeCompleted: progress.strikeCompleted,
                                working: working
                            )
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private var progressHeader: String {
        if working { return "Current work" }
        return "Latest work"
    }
}

private struct ThreadProgressRow: View {
    var entry: PlanEntry
    var state: PlanStepState?
    var showsState: Bool
    var strikeCompleted: Bool
    var working: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if showsState {
                ThreadProgressIcon(state: state, working: working)
                    .padding(.top, 1)
            }
            Text(entry.content)
                .font(JazFont.ui(13))
                .foregroundStyle(rowColor)
                .strikethrough(strikeCompleted && state == .completed)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(state == .active ? JazTheme.primarySoft.opacity(0.8) : JazTheme.bg)
        )
    }

    private var rowColor: Color {
        state == .completed ? JazTheme.ink3 : JazTheme.ink2
    }
}

private struct ThreadProgressIcon: View {
    var state: PlanStepState?
    var working: Bool

    var body: some View {
        switch state {
        case .active:
            if working {
                ProgressView()
                    .controlSize(.small)
                    .tint(JazTheme.running)
                    .frame(width: 16, height: 16)
            } else {
                Circle()
                    .strokeBorder(JazTheme.running, lineWidth: 1.4)
                    .frame(width: 12, height: 12)
                    .frame(width: 16, height: 16)
            }
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(JazTheme.ok)
                .frame(width: 16, height: 16)
        case .pending:
            Circle()
                .strokeBorder(JazTheme.ink3, lineWidth: 1)
                .frame(width: 12, height: 12)
                .frame(width: 16, height: 16)
        case nil:
            Circle()
                .fill(JazTheme.ink3)
                .frame(width: 4, height: 4)
                .frame(width: 16, height: 16)
        }
    }
}

private struct RuntimeSection: View {
    var session: JazSession
    var acpState: String?
    var acpModes: ACPModeState?

    var body: some View {
        ContextSection(title: "Runtime", systemImage: "cpu") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StatusDot(status: session.status, error: session.error)
                    RuntimeBadge(session: session)
                    ACPStateModeBadge(state: acpState, modes: acpModes)
                    Text(session.status.capitalized)
                        .font(JazFont.ui(13, weight: .medium))
                        .foregroundStyle(JazTheme.ink2)
                    Spacer()
                    Text(RelativeTime.string(from: session.lastAttentionAt))
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                }
                InfoRow(label: "Model", value: [session.modelProvider, session.model].compactMap { $0 }.joined(separator: " / "))
                InfoRow(label: "Reasoning", value: session.reasoningEffort ?? "")
                InfoRow(label: "Directory", value: session.runtimeRef?.cwd ?? session.runtimeRef?.projectPath ?? "")
            }
        }
    }
}

private struct UsageSection: View {
    var session: JazSession
    var usage: Usage

    private var summary: UsageSummary {
        UsageSummary(usage: usage, session: session)
    }

    var body: some View {
        ContextSection(title: "Tokens", systemImage: "chart.bar") {
            VStack(alignment: .leading, spacing: 9) {
                StatGrid(items: statItems)
                if summary.context > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Context")
                                .font(JazFont.ui(12))
                                .foregroundStyle(JazTheme.ink3)
                            Spacer()
                            Text(summary.contextLabel)
                                .font(JazFont.mono(12))
                                .foregroundStyle(JazTheme.ink)
                        }
                        if let percent = summary.contextPercent {
                            ProgressView(value: percent, total: 1)
                                .tint(JazTheme.primary)
                            Text("\(Int((percent * 100).rounded()))% of window")
                                .font(JazFont.mono(11))
                                .foregroundStyle(JazTheme.ink3)
                        }
                    }
                }
            }
        }
    }

    private var statItems: [(String, String)] {
        var items = [
            ("Input", formatTokens(summary.input)),
            ("Output", formatTokens(summary.output)),
            ("Cached", formatTokens(summary.cached)),
        ]
        if summary.cacheWrite > 0 {
            items.append(("Cache write", formatTokens(summary.cacheWrite)))
        }
        if summary.reasoning > 0 {
            items.append(("Reasoning", formatTokens(summary.reasoning)))
        }
        items.append(("Total", formatTokens(summary.total)))
        return items
    }
}

private struct ThreadManageSection: View {
    var session: JazSession
    var archiveBusy: Bool
    var pinBusy: Bool
    var error: String?
    var togglePinned: () -> Void
    var archive: () -> Void
    var unarchive: () -> Void

    private var archived: Bool {
        session.archived == true
    }

    private var pinned: Bool {
        session.pinned == true
    }

    private var busy: Bool {
        archiveBusy || pinBusy
    }

    var body: some View {
        ContextSection(title: "Manage", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 9) {
                if !archived {
                    ManageActionButton(
                        title: pinButtonTitle,
                        systemImage: pinSystemImage,
                        tint: pinned ? JazTheme.primary : JazTheme.ink3,
                        working: pinBusy,
                        disabled: busy,
                        action: togglePinned
                    )

                    Text(pinned ? "Pinned threads stay near the top of the active list." : "Keep this thread near the top of the active list.")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .padding(.horizontal, 2)
                }

                ManageActionButton(
                    title: archiveButtonTitle,
                    systemImage: archiveSystemImage,
                    tint: archived ? JazTheme.primary : JazTheme.ink3,
                    working: archiveBusy,
                    disabled: busy,
                    action: performPrimaryAction
                )

                Text(archived ? "Restores this thread to the active list." : "Archives this thread and its children.")
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .padding(.horizontal, 2)

                if let error {
                    Text(error)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.danger)
                        .padding(.horizontal, 2)
                }
            }
        }
    }

    private var pinButtonTitle: String {
        if pinBusy {
            return pinned ? "Unpinning..." : "Pinning..."
        }
        return pinned ? "Unpin thread" : "Pin thread"
    }

    private var pinSystemImage: String {
        if pinBusy { return "clock" }
        return pinned ? "pin.slash" : "pin"
    }

    private var archiveButtonTitle: String {
        if archiveBusy {
            return archived ? "Restoring..." : "Archiving..."
        }
        return archived ? "Restore thread" : "Archive thread"
    }

    private var archiveSystemImage: String {
        if archiveBusy { return "clock" }
        return archived ? "arrow.uturn.backward" : "archivebox"
    }

    private func performPrimaryAction() {
        if archived {
            unarchive()
        } else {
            archive()
        }
    }
}

private struct ManageActionButton: View {
    var title: String
    var systemImage: String
    var tint: Color
    var working: Bool
    var disabled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if working {
                    ProgressView()
                        .controlSize(.small)
                        .tint(tint)
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 18, height: 18)
                }

                Text(title)
                    .font(JazFont.ui(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)

                Spacer(minLength: 8)
            }
            .padding(.horizontal, 11)
            .frame(height: 40)
            .background(Capsule().fill(JazTheme.bg))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .opacity(disabled && !working ? 0.62 : 1)
        .accessibilityLabel(title)
    }
}

private struct RepoOverviewSection: View {
    var session: JazSession?
    var repo: RepoInfo?
    var changes: RepoChanges?
    var loading: Bool
    var error: String?
    var actionBusy: RepoActionKind?
    var actionError: String?
    var actionMessage: String?
    var refresh: () -> Void
    var showChanges: () -> Void
    var runAction: (RepoActionKind) -> Void
    var openURL: (URL) -> Void

    var body: some View {
        ContextSection(title: "Repository", systemImage: "folder.badge.gearshape") {
            if loading && repo == nil {
                SkeletonRows(count: 3)
            } else if let repo, repo.git || repo.worktreeMissing == true {
                VStack(alignment: .leading, spacing: 10) {
                    if repo.worktreeMissing == true {
                        Label("Worktree removed to save space", systemImage: "archivebox")
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink2)
                    } else {
                        BranchCopyRow(repo: repo)
                        InfoRow(label: "Status", value: repoStatus(repo))
                        InfoRow(label: "Remote", value: repo.remoteURL ?? repo.webURL ?? "")
                    }
                    if let changes {
                        Button(action: showChanges) {
                            HStack {
                                Label("\(changes.files.count) changed \(changes.files.count == 1 ? "file" : "files")", systemImage: "doc.on.doc")
                                    .font(JazFont.ui(13, weight: .medium))
                                Spacer()
                                ChangeCounts(added: changes.totalAdded, deleted: changes.totalDeleted)
                            }
                            .foregroundStyle(JazTheme.ink)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 40)
                            .background(Capsule().fill(JazTheme.bg))
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                    RepoActionControls(
                        repo: repo,
                        busy: actionBusy,
                        runAction: runAction,
                        openURL: openURL
                    )
                    RepoActionFeedback(error: actionError, message: actionMessage)
                    if let error {
                        Text(error)
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.danger)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    Text(session?.runtimeRef?.cwd?.isEmpty == false ? "No git repository detected." : "This thread has no working directory.")
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink2)
                    Button(action: refresh) {
                        Label("Refresh repository", systemImage: "arrow.clockwise")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct BranchCopyRow: View {
    var repo: RepoInfo

    @State private var copied = false
    @State private var copyToken = UUID()

    private var branchLabel: String {
        let value = repo.branch?.trimmed ?? ""
        return value.isEmpty ? "detached" : value
    }

    private var canCopy: Bool {
        !(repo.branch?.trimmed ?? "").isEmpty
    }

    var body: some View {
        Button {
            guard canCopy else { return }
            UIPasteboard.general.string = branchLabel
            withAnimation(.easeOut(duration: 0.16)) {
                copied = true
            }
            let token = UUID()
            copyToken = token
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await MainActor.run {
                    if copyToken == token {
                        withAnimation(.easeOut(duration: 0.16)) {
                            copied = false
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                RepoStateDot(repo: repo)
                Text(branchLabel)
                    .font(JazFont.mono(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let host = repo.host, !host.isEmpty {
                    Text(host)
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(copied ? JazTheme.primary : JazTheme.ink3)
                    .frame(width: 18, height: 18)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(Capsule().fill(JazTheme.bg))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!canCopy)
        .accessibilityLabel(copied ? "Copied branch name \(branchLabel)" : "Copy branch name \(branchLabel)")
        .onChange(of: branchLabel) { _, _ in
            copied = false
        }
    }
}

private struct RepoActionControls: View {
    var repo: RepoInfo
    var busy: RepoActionKind?
    var runAction: (RepoActionKind) -> Void
    var openURL: (URL) -> Void

    private var branch: String {
        repo.branch?.trimmed ?? ""
    }

    private var webURL: URL? {
        guard let value = repo.webURL, !value.isEmpty else { return nil }
        return URL(string: value)
    }

    private var branchPath: String {
        branch.split(separator: "/").map { String($0).urlPathEscaped }.joined(separator: "/")
    }

    private var onDefaultBranch: Bool {
        !branch.isEmpty && branch == repo.defaultBranch
    }

    private var prDisabled: Bool {
        webURL == nil || branch.isEmpty || onDefaultBranch || (repo.noCommits == true && repo.dirty != true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if repo.worktreeMissing == true {
                RepoActionButton(
                    title: busy == .restore ? "Restoring..." : "Restore worktree",
                    systemImage: "archivebox",
                    busy: busy == .restore,
                    disabled: busy != nil || repo.worktreeRestorable != true,
                    hint: repo.worktreeRestorable == true ? "Restores the saved session branch." : "Saved branch is unavailable."
                ) {
                    runAction(.restore)
                }
            } else {
                actionRows
                externalRows
            }
        }
    }

    @ViewBuilder
    private var actionRows: some View {
        if repo.dirty == true {
            RepoActionButton(
                title: busy == .commit ? "Committing..." : "Commit changes",
                systemImage: "checkmark",
                busy: busy == .commit,
                disabled: busy != nil,
                hint: "Commits everything with the thread title as the default message."
            ) {
                runAction(.commit)
            }
        }

        if repo.dirty != true, repo.needsPush == true {
            RepoActionButton(
                title: busy == .push ? "Pushing..." : "Push branch",
                systemImage: "arrow.up.to.line",
                busy: busy == .push,
                disabled: busy != nil
            ) {
                runAction(.push)
            }
        }

        if repo.isWorktree == true,
           repo.mainBranch?.trimmed.isEmpty == false,
           (repo.behind ?? 0) > 0 {
            RepoActionButton(
                title: busy == .update ? "Updating..." : "Update from \(repo.mainBranch ?? "main")",
                systemImage: "arrow.down.to.line",
                busy: busy == .update,
                disabled: busy != nil,
                hint: "Commits this thread's work, then merges the latest main branch into the worktree."
            ) {
                runAction(.update)
            }
        }

        if repo.isWorktree == true,
           repo.mainBranch?.trimmed.isEmpty == false,
           repo.dirty == true || repo.noCommits != true {
            RepoActionButton(
                title: busy == .merge ? "Handing off..." : "Hand off to \(repo.mainBranch ?? "main")",
                systemImage: "arrow.triangle.merge",
                busy: busy == .merge,
                disabled: busy != nil,
                hint: "Commits this thread's work and merges its branch into the main checkout."
            ) {
                runAction(.merge)
            }
        }

        if webURL != nil {
            RepoActionButton(
                title: busy == .createPullRequest ? "Preparing pull request..." : "Create pull request",
                systemImage: "arrow.triangle.pull",
                busy: busy == .createPullRequest,
                disabled: busy != nil || prDisabled,
                hint: pullRequestHint
            ) {
                runAction(.createPullRequest)
            }
        }
    }

    @ViewBuilder
    private var externalRows: some View {
        if let webURL {
            Divider().overlay(JazTheme.border)
                .padding(.vertical, 2)

            Text("GitHub")
                .font(JazFont.ui(11, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 2)
            if let pullsURL = URL(string: "\(webURL.absoluteString)/pulls") {
                RepoLinkButton(title: "Pull requests", systemImage: "arrow.triangle.pull", disabled: busy != nil) {
                    openURL(pullsURL)
                }
            }
            if !branch.isEmpty, let branchURL = URL(string: "\(webURL.absoluteString)/tree/\(branchPath)") {
                RepoLinkButton(title: "View branch", systemImage: "arrow.triangle.branch", disabled: busy != nil) {
                    openURL(branchURL)
                }
            }
            RepoLinkButton(title: "Open repository", systemImage: "safari", disabled: busy != nil) {
                openURL(webURL)
            }
        } else if repo.remoteURL?.isEmpty == false {
            Text("No GitHub remote configured.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 2)
            Text(repo.remoteURL ?? "")
                .font(JazFont.mono(11))
                .foregroundStyle(JazTheme.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 2)
        } else {
            Text("No GitHub remote configured.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 2)
        }
    }

    private var pullRequestHint: String? {
        if branch.isEmpty { return "Detached HEAD; check out a branch first." }
        if onDefaultBranch { return "Already on the default branch." }
        if repo.noCommits == true, repo.dirty != true { return "No changes on this branch yet." }
        if repo.dirty == true { return "Commits, pushes, then opens the pull request page." }
        if repo.hasUpstream != true { return "Pushes the branch, then opens the pull request page." }
        return nil
    }
}

private struct RepoActionButton: View {
    var title: String
    var systemImage: String
    var busy: Bool
    var disabled: Bool
    var hint: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(JazTheme.primary)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(disabled ? JazTheme.ink3 : JazTheme.primary)
                        .frame(width: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(disabled ? JazTheme.ink3 : JazTheme.ink)
                    if let hint, !hint.isEmpty {
                        Text(hint)
                            .font(JazFont.ui(11))
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, hint == nil ? 8 : 7)
            .frame(minHeight: 40)
            .background(
                RoundedRectangle(
                    cornerRadius: hint == nil ? JazTheme.radiusPill : JazTheme.radiusControl,
                    style: .continuous
                )
                .fill(disabled ? JazTheme.surface2.opacity(0.55) : JazTheme.bg)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
    }
}

private struct RepoLinkButton: View {
    var title: String
    var systemImage: String
    var disabled = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(disabled ? JazTheme.ink3.opacity(0.55) : JazTheme.ink3)
                    .frame(width: 16)
                Text(title)
                    .font(JazFont.ui(12, weight: .medium))
                    .foregroundStyle(disabled ? JazTheme.ink3 : JazTheme.primary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(disabled ? JazTheme.ink3.opacity(0.55) : JazTheme.ink3)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(Capsule().fill(disabled ? JazTheme.surface2.opacity(0.55) : JazTheme.bg))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
    }
}

private struct RepoActionFeedback: View {
    var error: String?
    var message: String?

    var body: some View {
        if let error, !error.isEmpty {
            Text(error)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.danger)
                .padding(.horizontal, 2)
        } else if let message, !message.isEmpty {
            Label(message, systemImage: "checkmark.circle.fill")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ok)
                .padding(.horizontal, 2)
        }
    }
}

private struct ChangesSummary: View {
    var changes: RepoChanges

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(changes.files.count) changed \(changes.files.count == 1 ? "file" : "files")")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                if let base = changes.base {
                    Text("Diff base \(shortRef(base))")
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                }
            }
            Spacer()
            ChangeCounts(added: changes.totalAdded, deleted: changes.totalDeleted)
        }
        .padding(12)
        .jazPanelBackground()
    }
}

private struct DiffFileDisclosure: View {
    @Environment(ThreadContextStore.self) private var contextStore

    var sessionID: String
    var file: RepoFileChange
    var base: String?
    var expanded: Bool
    var toggle: () -> Void
    var openFile: () -> Void

    private var key: String {
        contextStore.diffKey(sessionID: sessionID, file: file, base: base)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(JazTheme.ink3)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    FileStatusPill(status: file.status)
                    Text(file.oldPath.map { "\($0) -> \(file.path)" } ?? file.path)
                        .font(JazFont.mono(12))
                        .foregroundStyle(JazTheme.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    ChangeCounts(added: file.added, deleted: file.deleted, binary: file.binary == true)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().overlay(JazTheme.border)
                HStack {
                    Button(action: openFile) {
                        Label("Open file", systemImage: "doc.text.magnifyingglass")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                if contextStore.loadingDiffs.contains(key) {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.running)
                        Text("Loading diff")
                            .font(JazFont.mono(12))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .padding(12)
                } else if let error = contextStore.diffErrors[key] {
                    Text(error)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.danger)
                        .padding(12)
                } else if let patch = contextStore.fileDiffs[key] {
                    DiffPatchPreview(patch: patch)
                        .padding(.top, 8)
                }
            }
        }
        .jazPanelBackground()
    }
}

private struct DiffPatchPreview: View {
    var patch: RepoFilePatch

    private var hunks: [UnifiedDiffHunk] {
        UnifiedDiffParser.parse(patch.patch)
    }

    var body: some View {
        if patch.binary == true {
            DiffNotice("Binary file, no text diff.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
        } else if hunks.isEmpty || patch.patch.isEmpty {
            DiffNotice("No changes to show.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
        } else {
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(hunks.enumerated()), id: \.offset) { index, hunk in
                        if index > 0 {
                            DiffCollapsedLine(previous: hunks[index - 1], hunk: hunk)
                        }
                        ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                            DiffContentLine(line: line)
                        }
                    }
                    if patch.truncated == true {
                        DiffNotice("Diff truncated, the full change is larger than this preview.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
            .background(JazTheme.bg)
        }
    }
}

private struct DiffContentLine: View {
    var line: UnifiedDiffLine

    private var marker: String {
        switch line.kind {
        case .add: "+"
        case .delete: "-"
        case .context: " "
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            DiffLineNumber(value: line.oldNumber, kind: line.kind)
            DiffLineNumber(value: line.newNumber, kind: line.kind)
            Text(marker)
                .font(JazFont.mono(12))
                .foregroundStyle(markerColor)
                .frame(width: 22)
                .textSelection(.disabled)
            Text(line.text.isEmpty ? " " : line.text)
                .font(JazFont.mono(12))
                .foregroundStyle(JazTheme.ink2)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
                .padding(.trailing, 18)
        }
        .padding(.vertical, 2)
        .background(rowBackground)
    }

    private var markerColor: Color {
        switch line.kind {
        case .add: JazTheme.ok
        case .delete: JazTheme.danger
        case .context: Color.clear
        }
    }

    private var rowBackground: Color {
        switch line.kind {
        case .add: JazTheme.ok.opacity(0.13)
        case .delete: JazTheme.danger.opacity(0.13)
        case .context: Color.clear
        }
    }
}

private struct DiffLineNumber: View {
    var value: Int?
    var kind: UnifiedDiffLineKind

    var body: some View {
        Text(value.map(String.init) ?? "")
            .font(JazFont.mono(11))
            .foregroundStyle(foreground)
            .monospacedDigit()
            .frame(width: 42, alignment: .trailing)
            .padding(.trailing, 8)
            .background(background)
            .textSelection(.disabled)
    }

    private var foreground: Color {
        switch kind {
        case .add: JazTheme.ok
        case .delete: JazTheme.danger
        case .context: JazTheme.ink3
        }
    }

    private var background: Color {
        switch kind {
        case .add: JazTheme.ok.opacity(0.08)
        case .delete: JazTheme.danger.opacity(0.08)
        case .context: JazTheme.surface2.opacity(0.35)
        }
    }
}

private struct DiffCollapsedLine: View {
    var previous: UnifiedDiffHunk
    var hunk: UnifiedDiffHunk

    private var collapsedCount: Int {
        let oldGap = hunk.oldStart - (previous.oldStart + previous.oldLines)
        let newGap = hunk.newStart - (previous.newStart + previous.newLines)
        return max(0, oldGap, newGap)
    }

    private var label: String {
        let base = collapsedCount > 0
            ? "\(collapsedCount) unmodified \(collapsedCount == 1 ? "line" : "lines")"
            : "Unmodified lines"
        let context = hunk.context.trimmed
        return context.isEmpty ? base : "\(base)  \(context)"
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 42)
            Text(label)
                .font(JazFont.mono(12))
                .foregroundStyle(JazTheme.ink3)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 9)
        .padding(.trailing, 18)
        .background(JazTheme.surface2.opacity(0.55))
    }
}

private struct DiffNotice: View {
    var message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Text(message)
            .font(JazFont.ui(12))
            .foregroundStyle(JazTheme.ink3)
            .italic()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FilePreview: View {
    var file: SessionFileRead
    var highlightLine: Int?

    private var lines: [String] {
        (file.content ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private var syntaxPath: String {
        file.relativePath ?? file.path
    }

    private var highlightedLineNumber: Int? {
        guard let highlightLine,
              (1...max(lines.count, 1)).contains(highlightLine)
        else { return nil }
        return highlightLine
    }

    private var scrollTargetKey: String {
        "\(file.path):\(highlightLine ?? 0):\(file.size):\(file.truncated == true)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(file.relativePath ?? file.path)
                    .font(JazFont.mono(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(fileSize(file.size) + (file.truncated == true ? " truncated" : ""))
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink3)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(JazTheme.surface)

            Divider().overlay(JazTheme.border)

            if file.binary == true {
                EmptyContextState(
                    systemImage: "doc.zipper",
                    title: "Binary file",
                    message: "This file cannot be previewed as text."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                let lineNumber = index + 1
                                HStack(alignment: .top, spacing: 10) {
                                    Text("\(lineNumber)")
                                        .font(JazFont.mono(11))
                                        .foregroundStyle(highlightLine == lineNumber ? JazTheme.primary : JazTheme.ink3)
                                        .frame(width: 42, alignment: .trailing)
                                        .textSelection(.disabled)
                                    Text(renderedLine(line))
                                        .textSelection(.enabled)
                                }
                                .padding(.vertical, 2)
                                .padding(.trailing, 18)
                                .background(highlightLine == lineNumber ? JazTheme.primarySoft : Color.clear)
                                .id(lineNumber)
                            }
                        }
                        .padding(.vertical, 10)
                    }
                    .background(JazTheme.bg)
                    .onAppear {
                        scrollToHighlightedLine(proxy, animated: false)
                    }
                    .onChange(of: scrollTargetKey) { _, _ in
                        scrollToHighlightedLine(proxy, animated: true)
                    }
                }
            }
        }
    }

    private func scrollToHighlightedLine(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let highlightedLineNumber else { return }
        let action = {
            proxy.scrollTo(highlightedLineNumber, anchor: .center)
        }
        if animated {
            withAnimation(.easeOut(duration: 0.18), action)
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    private func renderedLine(_ line: String) -> AttributedString {
        CodeSyntaxHighlighter.attributedLine(
            line.isEmpty ? " " : line,
            path: syntaxPath,
            fontSize: 12
        )
    }
}

private struct ContextSection<Content: View>: View {
    var title: String
    var systemImage: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(width: 16)
                Text(title)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Spacer()
            }
            content
        }
        .padding(12)
        .jazPanelBackground()
    }
}

private struct InfoRow: View {
    var label: String
    var value: String

    var body: some View {
        if !value.trimmed.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 72, alignment: .leading)
                Text(value)
                    .font(label == "Directory" || label == "Remote" ? JazFont.mono(12) : JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink2)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
        }
    }
}

private struct StatGrid: View {
    var items: [(String, String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
            ForEach(items, id: \.0) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.0)
                        .font(JazFont.ui(11))
                        .foregroundStyle(JazTheme.ink3)
                    Text(item.1)
                        .font(JazFont.mono(14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
            }
        }
    }
}

private struct ChangeCounts: View {
    var added: Int
    var deleted: Int
    var binary = false

    var body: some View {
        if binary {
            Text("binary")
                .font(JazFont.mono(11))
                .foregroundStyle(JazTheme.ink3)
        } else {
            HStack(spacing: 5) {
                Text("+\(added)")
                    .foregroundStyle(added > 0 ? JazTheme.ok : JazTheme.ink3)
                Text("-\(deleted)")
                    .foregroundStyle(deleted > 0 ? JazTheme.danger : JazTheme.ink3)
            }
            .font(JazFont.mono(11, weight: .medium))
        }
    }
}

private struct FileStatusPill: View {
    var status: String

    var body: some View {
        Text(statusLabel)
            .font(JazFont.mono(10, weight: .medium))
            .foregroundStyle(statusColor)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(Capsule().fill(statusColor.opacity(0.12)))
    }

    private var statusLabel: String {
        switch status {
        case "untracked": "new"
        case "modified": "mod"
        case "renamed": "ren"
        case "deleted": "del"
        case "added": "add"
        default: status
        }
    }

    private var statusColor: Color {
        switch status {
        case "deleted": JazTheme.danger
        case "added", "untracked": JazTheme.ok
        case "renamed": JazTheme.primary
        default: JazTheme.ink3
        }
    }
}

private struct RepoStateDot: View {
    var repo: RepoInfo

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(repoStatus(repo))
    }

    private var color: Color {
        if repo.dirty == true { return JazTheme.running }
        if repo.needsPush == true { return JazTheme.primary }
        return JazTheme.ok
    }
}

private struct EmptyContextState: View {
    var systemImage: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text(title)
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(message)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(28)
    }
}

struct UsageSummary {
    var input: Int
    var output: Int
    var cached: Int
    var cacheWrite: Int
    var reasoning: Int
    var total: Int
    var context: Int
    var contextWindow: Int

    init(usage: Usage, session: JazSession? = nil) {
        input = usage.inputTokens ?? 0
        output = usage.outputTokens ?? 0
        cached = usage.cachedInputTokens ?? 0
        cacheWrite = usage.cachedWriteTokens ?? 0
        reasoning = usage.reasoningOutputTokens ?? 0
        total = usage.totalTokens ?? input + output + cached + cacheWrite + reasoning
        context = usage.contextTokens ?? 0
        contextWindow = usage.contextWindowTokens ?? Self.contextWindowHeuristic(for: session)
    }

    static func hasData(_ usage: Usage) -> Bool {
        let summary = UsageSummary(usage: usage)
        return summary.input + summary.output + summary.cached + summary.cacheWrite + summary.reasoning + summary.total + summary.context > 0
    }

    var contextPercent: Double? {
        guard context > 0, contextWindow > 0 else { return nil }
        return min(1, Double(context) / Double(contextWindow))
    }

    var contextLabel: String {
        if contextWindow > 0 {
            return "\(formatTokens(context)) / \(formatTokens(contextWindow))"
        }
        return formatTokens(context)
    }

    private static func contextWindowHeuristic(for session: JazSession?) -> Int {
        guard let session else { return 0 }
        let model = (session.model ?? "").lowercased()
        let agent = (session.runtimeRef?.agent ?? "").lowercased()

        if model == "gpt-5.5" { return 1_050_000 }
        if model.contains("[1m]") { return 1_000_000 }
        if agent == "claude", model.isEmpty || model == "default" { return 1_000_000 }
        if agent == "grok", model.isEmpty { return 512_000 }
        if model.contains("fable") || model.contains("opus") { return 1_000_000 }
        if model.contains("grok-build") { return 512_000 }
        if model.contains("claude") ||
            model.contains("sonnet") ||
            model.contains("haiku") {
            return 200_000
        }
        if model.contains("gpt-5") || model.contains("codex") {
            return 400_000
        }
        if model.contains("grok") || model.contains("composer") {
            return 200_000
        }
        if model.contains("gemini") {
            return 1_000_000
        }
        return 0
    }
}

private func repoStatus(_ repo: RepoInfo) -> String {
    if repo.worktreeMissing == true { return "Worktree missing" }
    if repo.dirty == true { return "Uncommitted changes" }
    if repo.needsPush == true { return "Unpushed commits" }
    return "Working tree clean"
}

func formatTokens(_ value: Int) -> String {
    if value < 1_000 { return String(value) }
    if value < 1_000_000 { return trimZero(String(format: "%.1f", Double(value) / 1_000)) + "k" }
    return trimZero(String(format: "%.1f", Double(value) / 1_000_000)) + "M"
}

private func trimZero(_ value: String) -> String {
    value.hasSuffix(".0") ? String(value.dropLast(2)) : value
}

private func fileSize(_ size: Int) -> String {
    if size < 1024 { return "\(size) B" }
    if size < 1024 * 1024 { return trimZero(String(format: "%.1f", Double(size) / 1024)) + " KB" }
    return trimZero(String(format: "%.1f", Double(size) / 1024 / 1024)) + " MB"
}

private func shortRef(_ value: String) -> String {
    value.count > 18 && value.allSatisfy(\.isHexDigit) ? String(value.prefix(7)) : value
}
