import SwiftUI
import XCTest
import WebKit
@testable import jaz

@MainActor
final class InlineMCPAppsTests: XCTestCase {
    private func events() throws -> [SessionEvent] {
        let wire = #"""
        [
          {"seq":1,"session_id":"s","type":"acp_tool","at":"2026-12-13T09:00:00Z",
           "acp":{"id":"s","slug":"thread","session_id":"s","tool_calls":[
             {"id":"one","kind":"execute","title":"jaz_mcp: mcp_wolfram_main_WolframAlpha",
              "mcp":{"server_id":"wolfram:main","tool":"WolframAlpha","invocation_id":"a","plugin_id":"wolfram","plugin_name":"Wolfram","title":"Context","icon":"https://example.org/icon.png"}},
             {"id":"terminal","kind":"execute","raw_input":{"command":"git status"}},
             {"id":"two","kind":"execute","mcp":{"server_id":"wolfram:main","tool":"WolframAlpha","invocation_id":"b","plugin_name":"Wolfram","title":"Wolfram Context"}}
           ]}},
          {"seq":2,"session_id":"s","type":"acp_message","content":"Answer","at":"2026-12-13T09:00:01Z",
           "acp":{"id":"s","slug":"thread","session_id":"s"}},
          {"seq":3,"session_id":"s","type":"mcp_app","at":"2026-12-13T09:00:02Z",
           "mcp_app":{"server_id":"wolfram:main","tool":"WolframAlpha","presented":true,
            "mcp":{"server_id":"wolfram:main","tool":"WolframAlpha","invocation_id":"b","plugin_name":"Wolfram","title":"Wolfram Context"},
            "arguments":{"query":"integrate"},"result":{"content":[{"type":"text","text":"Second"}]}}},
          {"seq":4,"session_id":"s","type":"mcp_app","at":"2026-12-13T09:00:03Z",
           "mcp_app":{"server_id":"wolfram:main","tool":"WolframAlpha","presented":true,
            "mcp":{"server_id":"wolfram:main","tool":"WolframAlpha","invocation_id":"a","plugin_id":"wolfram","plugin_name":"Wolfram","title":"Context","icon":"https://example.org/icon.png"},
            "arguments":{"query":"integrate"},"result":{"_meta":{"notebookUrl":"private"},"structuredContent":{"valid":true},"content":[{"type":"text","text":"First"}]}}}
        ]
        """#
        return try JSONDecoder().decode([SessionEvent].self, from: Data(wire.utf8))
    }

    func testConcurrentReplayFollowsCallOrderAndKeepsShellIndependent() throws {
        let events = try events()
        let initial = TimelineBuilder.build(messages: [], events: Array(events.prefix(1)), sessionID: "s")
        XCTAssertEqual(initial.items.count, 3)
        guard case let .tools(plugin, _, _) = initial.items.first else { return XCTFail("Missing plugin") }
        XCTAssertFalse(ToolRendering.showsRunSummary(plugin))
        XCTAssertEqual(ToolRendering.toolRunLabel(plugin), "Wolfram Context")
        XCTAssertEqual(plugin.first?.pluginCall?.icon, "https://example.org/icon.png")
        XCTAssertEqual(ToolRendering.category(for: try XCTUnwrap(plugin.first)), .mcp)

        let timeline = TimelineBuilder.build(messages: [], events: Array(events.prefix(2)), liveEvents: Array(events.suffix(2)), sessionID: "s")
        let reloaded = try JSONDecoder().decode([SessionEvent].self, from: JSONEncoder().encode(events))
        XCTAssertEqual(timeline.items, TimelineBuilder.build(messages: [], events: reloaded, sessionID: "s").items)
        XCTAssertEqual(timeline.items.count, 4)
        guard case let .event(first, _) = timeline.items[0],
              case let .tools(commands, _, _) = timeline.items[1],
              case let .event(second, _) = timeline.items[2],
              case let .event(answer, _) = timeline.items[3] else { return XCTFail("Wrong placement") }
        XCTAssertEqual(ToolRendering.category(for: try XCTUnwrap(commands.first)), .command)
        XCTAssertEqual(ToolRendering.toolRunLabel(commands), "git status")
        XCTAssertEqual(first.mcpApp?.fallbackText, "First")
        XCTAssertEqual(second.mcpApp?.fallbackText, "Second")
        XCTAssertEqual(second.mcpApp?.entry.title, "Wolfram Context")
        XCTAssertEqual(answer.content, "Answer")
        let find = TranscriptFindContent(item: timeline.items[0], timeline: timeline, sessionID: "s")
        XCTAssertEqual(find.details, ["Wolfram Context", "First"])
        let shown = BotChatBuilder.build(messages: [], events: events).entries.compactMap { entry -> String? in
            guard case let .mcpApp(app) = entry.content else { return nil }
            return app.fallbackText
        }
        XCTAssertEqual(shown, ["First", "Second"])
    }

    func testLiveCardsInOneCallBatchHaveDistinctIdentities() throws {
        var events = try events()
        events[0].acp?.toolCalls?[2].startedAt = "2026-12-13T08:59:59Z"
        for sequence: Int? in [nil, 0] {
            events[2].seq = sequence
            events[3].seq = sequence
            let cards = BotChatBuilder.build(messages: [], events: events).entries.filter {
                if case .mcpApp = $0.content { return true }
                return false
            }
            XCTAssertEqual(Set(cards.map(\.id)).count, 2)
            XCTAssertEqual(cards.first?.date, cards.last?.date)
            let timeline = TimelineBuilder.build(messages: [], events: events, sessionID: "s")
            let ids = timeline.items.compactMap { item -> String? in
                guard case let .event(event, _) = item, event.presentedMCPApp != nil else { return nil }
                XCTAssertEqual(item.id, event.id)
                return item.id
            }
            XCTAssertEqual(ids, cards.map(\.id))
        }
    }

    func testCompletionOnlySnapshotsRestoreConcurrentInvocationOrder() throws {
        let events = try events()
        let calls = try XCTUnwrap(events[0].acp?.toolCalls)
        var first = events[0]
        first.acp?.toolCalls = [calls[0]]
        first.seq = 6
        first.at = "2026-12-13T09:00:06Z"
        var second = events[0]
        second.acp?.toolCalls = [calls[2]]
        second.seq = 5
        second.at = "2026-12-13T09:00:05Z"
        for hasFirstSequence in [true, false] {
            first.firstSeq = hasFirstSequence ? 1 : nil
            second.firstSeq = hasFirstSequence ? 2 : nil
            first.acp?.toolCalls?[0].startedAt = hasFirstSequence ? nil : "2026-12-13T09:00:00Z"
            second.acp?.toolCalls?[0].startedAt = hasFirstSequence ? nil : "2026-12-13T09:00:01Z"
            let timeline = TimelineBuilder.build(messages: [], events: [events[2], events[3], second, first], sessionID: "s")
            XCTAssertEqual(timeline.items.count, 2)
            let results = timeline.items.compactMap { item -> String? in
                guard case let .event(event, _) = item else { return nil }
                return event.mcpApp?.fallbackText
            }
            XCTAssertEqual(results, ["First", "Second"])
        }
    }

    func testHiddenAndHistoricalResultsDoNotStealAnInvocation() throws {
        var events = try events()
        events[2].mcpApp?.presented = nil
        events[3].mcpApp?.mcp = nil
        let timeline = TimelineBuilder.build(messages: [], events: events, sessionID: "s")
        XCTAssertEqual(timeline.items.count, 5)
        XCTAssertEqual(timeline.turns.first?.toolCallIDs, ["one", "two", "terminal"])
        guard case let .event(last, _) = timeline.items.last else { return XCTFail("Missing unpaired result") }
        XCTAssertEqual(last.mcpApp?.fallbackText, "First")
        let legacy = ACPToolCall(id: "legacy", kind: "execute", rawInput: .object([
            "server": .string("jaz_mcp"), "tool": .string("mcp_wolfram_main_WolframAlpha"), "arguments": .object([:])
        ]))
        XCTAssertEqual(ToolRendering.toolRunLabel([legacy]), "Wolfram Alpha")
        XCTAssertEqual(ToolRendering.category(for: legacy), .mcp)
    }

    func testConsecutivePluginCallsStayTogetherAndVisibleAcrossATurnBoundary() throws {
        var events = try events()
        events[0].acp?.toolCalls?.remove(at: 1)
        let next = ChatMessage(seq: 10, role: "user", content: "Next", createdAt: "2026-12-13T09:00:01.500Z")
        let timeline = TimelineBuilder.build(messages: [next], events: events, sessionID: "s")
        XCTAssertEqual(timeline.turns.count, 2)
        let first = try XCTUnwrap(timeline.turns.first)
        guard case let .tools(plugins, _, _) = first.items.first else { return XCTFail("Missing plugin run") }
        XCTAssertEqual(ToolRendering.toolRunLabel(plugins), "Wolfram · 2 calls")
        XCTAssertEqual(TranscriptTurnSections.activeSections(for: first).map(\.id), first.items.map(\.id))
        XCTAssertFalse(TimelineBuilder.classifyTurnItems(first.items, timeline: timeline).result.isEmpty)
        XCTAssertTrue(TimelineBuilder.classifyTurnItems(first.items, timeline: timeline).work.isEmpty)
        XCTAssertEqual(timeline.turns.last?.items.count, 2)
    }

    func testLegacySnapshotWithShellFirstKeepsThePluginVisible() throws {
        var snapshot = try XCTUnwrap(events().first)
        snapshot.type = "acp"
        snapshot.acp?.toolCalls?.removeFirst()
        let timeline = TimelineBuilder.build(messages: [], events: [snapshot], sessionID: "s")
        let turn = try XCTUnwrap(timeline.turns.first)
        XCTAssertEqual(TranscriptTurnSections.activeSections(for: turn).map(\.id), turn.items.map(\.id))
        let shown = TimelineBuilder.classifyTurnItems(timeline.items, timeline: timeline)
        XCTAssertEqual(shown.result.count, 1)
        XCTAssertTrue(shown.work.isEmpty)
    }

    func testWebKitReplayTimeoutRetryAndIntrinsicSize() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "InlineMCPAppsTests.\(UUID().uuidString)"))
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        var resource = "<html></html>"
        var toolCalls = 0
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/mcp/apps/wolfram:main/resource":
                XCTAssertEqual(request.url?.query, "tool=WolframAlpha")
                return (200, try JSONEncoder().encode(["html": resource]))
            case "/v1/mcp/apps/wolfram:main/tools/call":
                toolCalls += 1
                return (200, Data(#"{"content":[]}"#.utf8))
            default:
                return (200, Data("{}".utf8))
            }
        }
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).inline.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        let app = try XCTUnwrap(events().last?.mcpApp)
        let host = MCPAppHost(.inline(app), connection: connection, timeout: .seconds(3))
        let shown = try showInWindow(MCPAppWebView(webView: host.webView), size: CGSize(width: 390, height: 420))
        defer {
            host.close()
            shown.window.isHidden = true
            shown.window.rootViewController = nil
            connection.signOut()
            transport.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }
        host.openURL = { _ in XCTFail("Background app tried to open a link") }
        host.sendPrompt = { _ in XCTFail("Background app tried to send a prompt") }
        host.setEnvironment(colorScheme: .light, bottomInset: 0)
        await host.activate()
        let timedOut = await settles(within: .seconds(5)) { host.phase != .loading }
        XCTAssertTrue(timedOut)
        XCTAssertEqual(host.phase, .failed("The app took too long to respond."))

        resource = Self.widget
        await host.activate()
        let ready = await layoutSettles(shown.window, within: .seconds(5)) { host.phase == .ready && host.height == 315 }
        XCTAssertTrue(ready, "\(host.phase), height \(host.height)")
        host.setEnvironment(colorScheme: .dark, bottomInset: 0)
        let resized = await settles { host.height == 460 }
        XCTAssertTrue(resized, "Height \(host.height)")
        XCTAssertFalse(host.webView.configuration.websiteDataStore.isPersistent)
        host.setEnvironment(colorScheme: .light, bottomInset: 0)
        let failed = await settles { host.phase == .failed("Some of the app’s content couldn’t load.") }
        XCTAssertTrue(failed)
        var inline = app
        inline.mcp?.icon = nil
        let card = InlineMCPAppView(app: inline, sendPrompt: { _ in XCTFail("Unexpected prompt") })
            .environment(connection)
            .environment(\.colorScheme, .light)
        let window = try showInWindow(card, size: CGSize(width: 390, height: 600)).window
        defer {
            AccessibilityAutomation.restore()
            window.isHidden = true
            window.rootViewController = nil
        }
        let drawn = await layoutSettles(window, within: .seconds(8)) {
            window.descendants(of: WKWebView.self).first?.bounds.height == 315
        }
        XCTAssertTrue(drawn)
        let page = try XCTUnwrap(window.descendants(of: WKWebView.self).first)
        let pressed = await window.activate("Wolfram Context")
        XCTAssertTrue(pressed)
        let collapsed = await layoutSettles(window) { window.descendants(of: WKWebView.self).isEmpty }
        XCTAssertTrue(collapsed)
        let remaining = try await page.evaluateJavaScript("document.querySelectorAll('iframe').length")
        XCTAssertEqual(remaining as? Int, 0)
        XCTAssertEqual(toolCalls, 0)
    }

    private static let widget = #"""
    <!doctype html>
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'">
    <script>
    const post = (method, params) => parent.postMessage({jsonrpc:'2.0', method, params}, '*')
    const initialize = () => parent.postMessage({jsonrpc:'2.0', id:1, method:'ui/initialize', params:{
      appInfo:{name:'Widget', version:'1'}, appCapabilities:{availableDisplayModes:['inline']}, protocolVersion:'2026-01-26'
    }}, '*')
    let connected = false
    let delivered = false
    let input
    window.addEventListener('message', ({data}) => {
      if (data.id === 1 && data.result?.hostContext?.displayMode === 'inline') {
        if (connected) return post('jaz/widget-error', {message:'Duplicate initialization'})
        connected = true
        post('ui/notifications/initialized', {})
        initialize()
        post('ui/notifications/initialized', {})
      }
      if (data.method === 'ui/notifications/tool-input') input = data.params.arguments
      if (data.method === 'ui/notifications/tool-result') {
        if (delivered) return post('jaz/widget-error', {message:'Duplicate result'})
        delivered = true
        let isolated = false
        try {
          void parent.document
        } catch {
          isolated = true
        }
        if (isolated && !document.cookie && input?.query === 'integrate' &&
            data.params?._meta?.notebookUrl === 'private' && data.params.structuredContent.valid === true &&
            data.params.content[0].text === 'First') {
          parent.postMessage({jsonrpc:'2.0', id:2, method:'ui/message', params:{
            role:'user', content:[{type:'text', text:'unsolicited'}]
          }}, '*')
        }
      }
      if (data.id === 2 && data.result?.isError) {
        parent.postMessage({jsonrpc:'2.0', id:3, method:'ui/open-link', params:{url:'https://example.invalid'}}, '*')
      }
      if (data.id === 3 && data.result?.isError) {
        post('jaz/intrinsic-height', {height: new Function('return 315')()})
      }
      if (data.method === 'ui/notifications/host-context-changed' && data.params.theme === 'light') {
        post('jaz/widget-error', {message:'Unavailable'})
      }
      if (data.method === 'ui/notifications/host-context-changed' && data.params.theme === 'dark') {
        post('ui/notifications/size-changed', {height:460})
        post('jaz/intrinsic-height', {height:80})
      }
    })
    initialize()
    </script>
    """#
}
