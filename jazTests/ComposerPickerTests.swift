import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class ComposerPickerTests: XCTestCase {
    func testMentionReplacesQueryAtCaretAndKeepsRestOfDraft() throws {
        let text = "📎 Use @gmaill tomorrow"
        let caret = text.index(text.startIndex, offsetBy: "📎 Use @gma".count)
        let trigger = try XCTUnwrap(MentionCodec.activeTrigger(in: text, at: caret))
        let result = MentionCodec.replacingQuery(in: text, trigger: trigger, with: "@Gmail")
        XCTAssertEqual(result.text, "📎 Use @Gmail tomorrow")
        XCTAssertEqual(result.caret, "📎 Use @Gmail ".count)
        XCTAssertNil(MentionCodec.activeTrigger(atEndOf: "you@example.com"))
    }

    func testPluginAndFileWithTheSameNameKeepTheirOwnTargets() throws {
        let plugin = InlineMentionToken(display: "@Search", expansion: "[@Search](plugin:search)")
        let file = InlineMentionToken(display: "@Search", expansion: "[@Search](/project/Search)")
        var draft = ComposerDraft(text: "@Search @sea", tokens: [plugin.display: plugin])
        let trigger = try XCTUnwrap(MentionCodec.activeTrigger(atEndOf: draft.text))
        _ = draft.insert(file, replacing: trigger)
        let expanded = MentionCodec.expandMentions(in: draft.text, insertedTokens: draft.tokens, fileIndex: nil)
        XCTAssertEqual(MentionCodec.decode(expanded).compactMap { $0.mention?.target }, ["plugin:search", "/project/Search"])
        draft.remove(plugin)
        XCTAssertEqual(draft.text, "@Search (2) ")
        let remaining = MentionCodec.expandMentions(in: draft.text, insertedTokens: draft.tokens, fileIndex: nil)
        XCTAssertEqual(MentionCodec.decode(remaining).compactMap { $0.mention?.target }, ["/project/Search"])
    }

    func testProjectIndexReadsCloudDirectoriesUsingTheirFullProjectRelativePath() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubBackendURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }
        var visited: [String] = []
        // space_files.go returns projectfs.Node entries, with path relative to the mount.
        StubBackendURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/v1/spaces/spc_example/files")
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
            visited.append(path)
            if path == "Removed" { return (404, Data()) }
            let json = if path.isEmpty {
                #"{"path":"","entries":[{"path":"Release notes","kind":"dir"},{"path":"Removed","kind":"dir"}]}"#
            } else {
                #"{"path":"Release notes","entries":[{"path":"Release notes/Checklist.md","kind":"file","size_bytes":42,"content_type":"text/markdown"}]}"#
            }
            return (200, Data(json.utf8))
        }
        let api = ProjectsAPI(client: APIClient(baseURL: "https://picker-project.invalid", token: "test-token", session: session))
        let index = try await api.fileMentionIndex(projectID: "spc_example")
        XCTAssertEqual(visited.first, "")
        XCTAssertEqual(Set(visited.dropFirst()), ["Release notes", "Removed"])
        let trigger = try XCTUnwrap(MentionCodec.activeTrigger(atEndOf: "@check"))
        let token = try XCTUnwrap(ComposerMentionSuggester.fileSuggestions(index: index, trigger: trigger).first?.token)
        XCTAssertEqual(token.expansion, "[@Release notes/Checklist.md](</project/Release notes/Checklist.md>)")
    }

    func testReopeningPickerJoinsTheLookupOwnedByItsWorkspace() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: config)
        let suite = "PickerFileLookup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let services = AppServices(defaults: defaults, session: transport)
        var release: CheckedContinuation<Void, Never>?
        var requests = 0
        defer {
            release?.resume()
            services.connection.signOut()
            transport.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
            defaults.removePersistentDomain(forName: suite)
        }
        StubBackendURLProtocol.handler = { request in
            guard request.url?.path == "/v1/workspace/files" else { return (200, Data("{}".utf8)) }
            requests += 1
            if requests == 1 {
                await withCheckedContinuation { release = $0 }
            }
            return (200, Data(#"{"root":"/sample","entries":[{"path":"check.md","dir":false}],"truncated":false}"#.utf8))
        }
        let error = await services.connection.connect(
            rawURL: "https://\(UUID().uuidString.lowercased()).picker.invalid/#/connect?key=test-root"
        )
        XCTAssertNil(error)
        let source = WorkspaceFileSource.workspace("/sample")
        let first = Task { await services.workspaceFiles.load(source) }
        let requested = await settles { release != nil }
        XCTAssertTrue(requested)
        first.cancel()

        var reopened = false
        var finished = false
        let second = Task {
            reopened = true
            await services.workspaceFiles.load(source)
            finished = true
        }
        let joined = await settles { reopened }
        XCTAssertTrue(joined)
        XCTAssertFalse(finished)
        release?.resume()
        release = nil
        await second.value
        await first.value
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(services.workspaceFiles.indexes[source]?.entries.map(\.path), ["check.md"])
    }

    func testBothComposersOpenSourcesSearchAndInsertFromTheLiveCatalog() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EventStreamURLProtocol.self, StubBackendURLProtocol.self]
        let transport = URLSession(configuration: config)
        let suite = "ComposerPickerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let services = AppServices(defaults: defaults, session: transport)
        defer {
            AccessibilityAutomation.restore()
            services.streams.clear()
            services.connection.signOut()
            transport.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
            defaults.removePersistentDomain(forName: suite)
        }
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/spaces" { return (404, Data()) }
            let json = switch request.url?.path {
            case "/v1/projects":
                #"{"projects":[{"name":"Sample","path":"/sample","git":false}]}"#
            case "/v1/settings/agents":
                #"{"agents":["codex"],"acp":{"codex":{"enabled":true,"model":"gpt-6.2-sol","reasoning_effort":"medium"}}}"#
            case "/v1/plugins":
                #"""
                {"plugins":[
                  {"id":"gmail","name":"gmail","display_name":"Gmail","installed":true,"enabled":true,"origin":"builtin",
                   "auth":{"kind":"oauth","status":"connected","connected":true}},
                  {"id":"google_calendar","name":"google_calendar","display_name":"Google Calendar","installed":true,
                   "enabled":true,"origin":"builtin","auth":{"kind":"oauth","status":"connected","connected":true}},
                  {"id":"slack","name":"slack","display_name":"Slack","installed":true,"enabled":true,"origin":"builtin",
                   "auth":{"kind":"oauth","status":"disconnected","connected":false}},
                  {"id":"github","name":"github","display_name":"GitHub","installed":true,"enabled":false,"origin":"builtin"}]}
                """#
            case "/v1/skills":
                #"{"skills":[{"name":"release-notes","path":"/sample/.agents/skills/release-notes/SKILL.md"}]}"#
            case "/v1/workspace/files":
                #"{"root":"/sample","entries":[{"path":"docs/Checklist.md","dir":false},{"path":"docs","dir":true}],"truncated":false}"#
            case "/v1/threads/picker/queue": ThreadWireFixture.queue()
            case "/v1/threads/picker/messages":
                #"""
                {"session":{"id":"picker","slug":"picker","title":"Release checklist","status":"idle","runtime":"acp",
                 "runtime_ref":{"type":"acp","agent":"codex","cwd":"/sample"},"created_at":"2026-12-23T20:00:00Z",
                 "updated_at":"2026-12-23T20:00:00Z","last_attention_at":"2026-12-23T20:00:00Z"},
                 "messages":[{"seq":1,"role":"user","content":"Review the release checklist and turn it into a short plan.",
                  "blocks":[],"created_at":"2026-12-23T20:00:00Z"}],"events":[],"history_revision":1}
                """#
            default: #"{}"#
            }
            return (200, Data(json.utf8))
        }
        let error = await services.connection.connect(
            rawURL: "https://\(UUID().uuidString.lowercased()).picker.invalid/#/connect?key=test-root"
        )
        XCTAssertNil(error)
        await services.sessions.loadMetadata()
        let loaded = await services.sessions.loadThread(id: "picker")
        XCTAssertTrue(loaded)

        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            for newChat in [true, false] {
                if newChat {
                    services.navigation.showNewChat(projectPath: "/sample")
                } else {
                    services.navigation.selectSession("picker")
                }
                services.preferences.setDraft(ComposerDraft(text: "", tokens: [:]), for: "picker")
                services.preferences.setDraft(ComposerDraft(text: "", tokens: [:]), for: AppPreferences.newSessionDraftKey)
                let (window, _) = try showInWindow(
                    NavigationStack {
                        if newChat {
                            NewChatView(initialProjectPath: "/sample", sharedPhotos: SharedPhotoDraft())
                        } else {
                            ChatView(sessionID: "picker")
                        }
                    }
                    .environment(services: services)
                    .tint(JazTheme.primary)
                )
                window.overrideUserInterfaceStyle = style
                window.makeKeyAndVisible()
                defer { window.isHidden = true }

                let screen = newChat ? "new-chat" : "chat"
                try await tap(newChat ? "Message your assistant…" : "Reply to jaz", in: window)
                let focused = await settles { window.descendants(of: UITextView.self).contains(where: \.isFirstResponder) }
                XCTAssertTrue(focused)
                let field = try XCTUnwrap(window.descendants(of: UITextView.self).first(where: \.isFirstResponder))
                let baseline = await settledEditorFrame(field, in: window)
                attachPicture(of: window, named: "\(screen)-before-add-\(appearance)")
                let before = try await compactAttachFrame(in: window)
                try await tap("Attach", in: window)
                let opened = await settles { self.menuItem("Camera", in: window) != nil }
                guard opened else { return XCTFail("Attachment menu did not open") }
                // Tap away without selecting anything, then reopen from the same row.
                let outside = CGPoint(x: window.bounds.maxX - 20, y: window.safeAreaInsets.top + 16)
                let dismissed = await SyntheticFinger.tap(outside, in: window)
                XCTAssertTrue(dismissed)
                let closed = await settles { self.menuItem("Camera", in: window) == nil }
                XCTAssertTrue(closed)
                let restored = await settledEditorFrame(field, in: window)
                XCTAssertEqual(restored.width, baseline.width, accuracy: 1)
                XCTAssertEqual(restored.height, baseline.height, accuracy: 1)
                attachPicture(of: window, named: "\(screen)-dismiss-add-\(appearance)")
                try await choosePlugins(in: window, dragging: !newChat, captureName: "\(screen)-add-\(appearance)")
                let gmail = await window.accessibilityFrame(of: "Gmail, Plugin")
                if gmail == nil { XCTFail(try recognizedText(in: window)) }
                _ = try XCTUnwrap(gmail, "Connected Gmail should appear")
                let withMention = await settledEditorFrame(field, in: window)
                XCTAssertEqual(withMention.height, baseline.height, accuracy: 1)
                let after = try await compactAttachFrame(in: window)
                XCTAssertEqual(after.midX, before.midX, accuracy: 1)
                XCTAssertEqual(after.midY, before.midY, accuracy: 1)
                XCTAssertFalse(window.containsAccessibilityElement("Slack, Plugin"))
                XCTAssertFalse(window.containsAccessibilityElement("GitHub, Plugin"))
                try await capture(window, name: "\(screen)-mentions-\(appearance)")

                let editor = try XCTUnwrap(window.descendants(of: UITextView.self).first(where: \.isFirstResponder))
                editor.insertText("gma")
                let filtered = await settles { !window.containsAccessibilityElement("Google Calendar, Plugin") }
                XCTAssertTrue(filtered)
                if !newChat {
                    editor.resignFirstResponder()
                    let closed = await settles { !window.containsAccessibilityElement("Gmail, Plugin") }
                    XCTAssertTrue(closed)
                    try await choosePlugins(in: window, dragging: false, captureName: nil)
                    let resumed = await settles { editor.isFirstResponder && window.containsAccessibilityElement("Gmail, Plugin") }
                    XCTAssertTrue(resumed)
                    XCTAssertEqual(editor.text, "@gma")
                }
                try await tap("Gmail, Plugin", in: window)
                let inserted = await settles { editor.text == "@Gmail " }
                XCTAssertTrue(inserted, editor.text)
                editor.insertText("@rele")
                try await tap("release-notes, Skill", in: window)
                let skill = await settles { editor.text == "@Gmail $release-notes " }
                XCTAssertTrue(skill, editor.text)
                editor.insertText("@check")
                try await tap("docs/Checklist.md, File", in: window)
                let file = await settles { editor.text == "@Gmail $release-notes @docs/Checklist.md " }
                XCTAssertTrue(file, editor.text)
                editor.resignFirstResponder()
            }
        }
    }

    private func settledEditorFrame(_ editor: UITextView, in window: UIWindow) async -> CGRect {
        var previous = CGRect.zero
        let stable = await layoutSettles(window) {
            let frame = editor.convert(editor.bounds, to: window)
            defer { previous = frame }
            return editor.window === window && !frame.isEmpty && frame == previous
        }
        XCTAssertTrue(stable, "The composer should settle after the keyboard or menu moves")
        return previous
    }

    private func compactAttachFrame(in window: UIWindow) async throws -> CGRect {
        let frame = await window.accessibilityFrame(of: "Attach")
        let rect = try XCTUnwrap(frame)
        XCTAssertEqual(rect.width, 44, accuracy: 1)
        XCTAssertEqual(rect.height, InputSurface.compactRowHeight, accuracy: 1)
        return rect
    }

    private func menuItem(_ title: String, in window: UIWindow) -> UILabel? {
        window.descendants(of: UILabel.self).first { $0.text == title && !$0.isHidden && $0.window === window }
    }

    /// New chat taps the menu; the thread keeps one finger down from + through selection.
    private func choosePlugins(in window: UIWindow, dragging: Bool, captureName: String?) async throws {
        let rect = try await compactAttachFrame(in: window)
        let start = window.convert(CGPoint(x: rect.midX, y: rect.midY), from: nil)
        let finger = try XCTUnwrap(SyntheticFinger(downAt: start, in: window))
        defer { if dragging { finger.lift() } }
        if !dragging {
            try? await Task.sleep(for: .milliseconds(90))
            finger.lift()
        }

        let titles = ["Camera", "Photos", "Files", "Plugins"]
        let opened = await settles { titles.allSatisfy { self.menuItem($0, in: window) != nil } }
        XCTAssertTrue(opened, "Expected the native attachment menu")
        if let captureName { try await capture(window, name: captureName) }
        let target = try XCTUnwrap(menuItem("Plugins", in: window))
        let end = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: window)
        if dragging {
            try await finger.drag(by: CGVector(dx: end.x - start.x, dy: end.y - start.y), steps: 16)
        } else {
            let tapped = await SyntheticFinger.tap(end, in: window)
            XCTAssertTrue(tapped)
        }
    }

    private func tap(_ label: String, in window: UIWindow) async throws {
        let frame = await window.accessibilityFrame(of: label)
        let rect = try XCTUnwrap(frame, label)
        let point = window.convert(CGPoint(x: rect.midX, y: rect.midY), from: nil)
        let tapped = await SyntheticFinger.tap(point, in: window)
        XCTAssertTrue(tapped, label)
    }

    private func capture(_ window: UIWindow, name: String) async throws {
        attachPicture(of: window, named: name)
        // Optional coordination with simctl for full-screen captures including the keyboard.
        guard let directory = ProcessInfo.processInfo.environment["JAZ_COMPOSER_CAPTURE_DIR"] else { return }
        let base = URL(fileURLWithPath: directory).appendingPathComponent(name)
        let ready = base.appendingPathExtension("ready")
        let done = base.appendingPathExtension("done")
        try Data().write(to: ready, options: .atomic)
        let captured = await settles(within: .seconds(8)) { FileManager.default.fileExists(atPath: done.path) }
        XCTAssertTrue(captured, name)
    }
}
