import Observation
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import jaz

/// A plugin's view in a thread: the sheet desktop's side panel becomes on iOS.
@MainActor
final class PluginViewTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var window: UIWindow?
    private var requests: [URLRequest] = []
    private var files = ["status.json": #"{"project":"Harbour DC3"}"#]
    private var savedState: String? = #"{"picked":2}"#
    private var sent: [(text: String, attachments: [AttachmentUpload])] = []
    private let agent = Agent()

    @Observable
    final class Agent {
        var state = ArtifactAgentState.idle
    }

    private let status = PluginView(
        reference: "tenders/status",
        title: "Tender status",
        widgetCode: """
        <main><p id="project"></p><p id="agent"></p><p id="saved"></p></main>
        <script>
          const draw = () => {
            document.getElementById('project').textContent = window.data.project;
            document.getElementById('agent').textContent = window.agentState;
            document.getElementById('saved').textContent = typeof window.setViewState + ' ' + JSON.stringify(window.viewState);
          };
          draw();
          window.onData(draw);
          window.onAgentState(draw);
        </script>
        """,
        file: "status.json"
    )

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PluginViewTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity(), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString).views.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        StubBackendURLProtocol.handler = { [unowned self] request in
            requests.append(request)
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/sessions/thread/file"):
                let path = query?.first { $0.name == "path" }?.value ?? ""
                let name = (path as NSString).lastPathComponent
                guard let content = files[name] else { return (404, Data(#"{"error":"File not found"}"#.utf8)) }
                let read = SessionFileRead(path: "/workspace/tender/\(name)", content: content, size: content.utf8.count)
                return (200, try JSONEncoder().encode(read))
            case ("GET", "/v1/sessions/thread/plugin-views/state"):
                guard let savedState else { return (500, Data(#"{"error":"unreadable"}"#.utf8)) }
                return (200, Data(savedState.utf8))
            case ("PUT", "/v1/sessions/thread/plugin-views/state"):
                savedState = String(decoding: try request.bodyData(), as: UTF8.self)
                return (204, Data())
            case ("POST", "/v1/sessions/thread/plugin-views"):
                let asked = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                let opened = PluginView(
                    reference: "tenders/\(asked["name"] ?? "")",
                    title: asked["title"] ?? "",
                    widgetCode: "<p id=\"quiz\">Questions for <span id=\"project\"></span></p><script>document.getElementById('project').textContent = window.data.project</script>",
                    file: asked["file"] ?? ""
                )
                return (200, try JSONEncoder().encode(opened))
            default:
                XCTFail("Unexpected request: \(request.httpMethod ?? "") \(request.url?.path ?? "")")
                return (500, Data())
            }
        }
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testAViewDrawsItsFileAndFollowsItWhileTheAgentWorksWithoutReloading() async throws {
        let web = try await openStatus()
        let drawn = await text(in: web, becomes: "Harbour DC3 idle function {\"picked\":2}")
        XCTAssertTrue(drawn, "The view starts with its file, the agent's state and what it saved")
        _ = try await web.evaluateJavaScript("window.typed = 'half an answer'; 0")

        files["status.json"] = #"{"project":"Harbour DC3 rev B"}"#
        agent.state = .working
        let followed = await text(in: web, becomes: "Harbour DC3 rev B working function {\"picked\":2}")
        XCTAssertTrue(followed, "A working agent's file is read again and the view hears both changes")

        files["status.json"] = #"{"project":"Harbour DC3 rev C"}"#
        let polled = await text(in: web, becomes: "Harbour DC3 rev C working function {\"picked\":2}")
        XCTAssertTrue(polled, "The file is read again while the agent keeps working")

        files["status.json"] = "{\"project\":"
        agent.state = .asking
        let asking = await text(in: web, becomes: "Harbour DC3 rev C asking function {\"picked\":2}")
        XCTAssertTrue(asking, "A file caught mid-write keeps what is drawn")

        files["status.json"] = #"{"project":"Harbour DC3 final"}"#
        agent.state = .idle
        let settled = await text(in: web, becomes: "Harbour DC3 final idle function {\"picked\":2}")
        XCTAssertTrue(settled, "The file is read once more when the work ends")
        let typed = try await web.evaluateJavaScript("window.typed") as? String
        XCTAssertEqual(typed, "half an answer", "Following the file never reloads the page")
        capture("Plugin view in the thread sheet")
    }

    func testAViewSavesItsStateForTheThreadAndCannotReplaceStateItNeverRead() async throws {
        let web = try await openStatus()
        _ = await text(in: web, becomes: "Harbour DC3 idle function {\"picked\":2}")
        _ = try await web.evaluateJavaScript("window.setViewState({ picked: 3, sent: false }); 0")
        let state = JSONValue.object(["picked": .integer(3), "sent": .bool(false)])
        let saved = await settle { self.savedState.flatMap(JSONValue.init(text:)) == state }
        XCTAssertTrue(saved, "Saved \(savedState ?? "nothing")")
        let save = try XCTUnwrap(requests.last { $0.httpMethod == "PUT" })
        let query = URLComponents(url: try XCTUnwrap(save.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "reference" }?.value, "tenders/status")
        XCTAssertEqual(query?.first { $0.name == "file" }?.value, "status.json")

        close()
        savedState = nil
        let unread = try await openStatus()
        let drawn = await text(in: unread, becomes: "Harbour DC3 idle undefined undefined")
        XCTAssertTrue(drawn, "A view whose state could not be read opens unable to save")
    }

    func testAViewOpensItsSiblingAFileBesideItsDataAndSendsToTheThread() async throws {
        let web = try await openStatus()
        _ = await text(in: web, becomes: "Harbour DC3 idle function {\"picked\":2}")

        _ = try await web.evaluateJavaScript("window.sendPrompt('Continue with this tender.', [new File(['pack'], 'pack.txt', { type: 'text/plain' })]); 0")
        let prompted = await settle { !self.sent.isEmpty }
        XCTAssertTrue(prompted)
        XCTAssertEqual(sent.first?.text, "Continue with this tender.")
        XCTAssertEqual(sent.first?.attachments.map(\.name), ["pack.txt"])
        XCTAssertEqual(sent.first?.attachments.map(\.mimeType), ["text/plain"])
        XCTAssertEqual(sent.first?.attachments.first?.data, Data("pack".utf8))

        _ = try await web.evaluateJavaScript("window.openView('practice', 'Know Your Tender'); 0")
        let opened = await settle { self.webViews.count == 2 }
        XCTAssertTrue(opened, "The sibling view is pushed over the first")
        let asked = try XCTUnwrap(requests.first { $0.httpMethod == "POST" })
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: try asked.bodyData()),
            ["reference": "tenders/status", "file": "status.json", "name": "practice", "title": "Know Your Tender"]
        )
        let quiz = try XCTUnwrap(webViews.first { $0 !== web })
        let questions = await text(in: quiz, becomes: "Questions for Harbour DC3")
        XCTAssertTrue(questions, "The sibling draws the caller's file")

        files["questions.md"] = "# Know your tender\n\nWhat is the rating?"
        _ = try await quiz.evaluateJavaScript("window.openLink('questions.md'); 0")
        let read = await settle {
            self.requests.contains { $0.url?.query()?.contains("path=/workspace/tender/questions.md") == true }
        }
        XCTAssertTrue(read, "A relative link opens the file beside the view's data")
    }

    func testAPluginsCardDrawsTheDataItWasShownWith() async throws {
        let artifact = ArtifactEvent(
            title: "Tender card",
            widgetCode: "<p id=\"project\"></p><script>document.getElementById('project').textContent = window.data.project + ' ' + typeof window.setViewState</script>",
            artifactType: "html",
            data: .object(["project": .string("Harbour </script> DC3")])
        )
        window = try showInWindow(ArtifactCard(artifact: artifact), size: CGSize(width: 393, height: 852)).window
        let appeared = await settle { !self.webViews.isEmpty }
        XCTAssertTrue(appeared)
        let drawn = await text(in: try XCTUnwrap(webViews.first), becomes: "Harbour </script> DC3 undefined")
        XCTAssertTrue(drawn, "A card has its data and nothing of a thread view's saved state")
    }

    private func openStatus() async throws -> WKWebView {
        let agent = agent
        let view = AgentFollowingSheet(agent: agent, view: status) { [unowned self] text, attachments in
            sent.append((text, attachments))
        }
        .environment(ThreadContextStore(connection: connection))
        .environment(connection)
        .environment(NavigationStore())
        .environment(SkillCatalogStore(connection: connection))
        window = try showInWindow(view, size: CGSize(width: 393, height: 852)).window
        window?.overrideUserInterfaceStyle = .light
        let appeared = await settle { !self.webViews.isEmpty }
        XCTAssertTrue(appeared, "The view opens once its file and saved state are read")
        return try XCTUnwrap(webViews.first)
    }

    private struct AgentFollowingSheet: View {
        var agent: Agent
        var view: PluginView
        var onSendPrompt: (String, [AttachmentUpload]) -> Void

        var body: some View {
            ThreadContentSheet(sessionID: "thread", destination: .view(view), agentState: agent.state, onSendPrompt: onSendPrompt)
        }
    }

    private func close() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private var webViews: [WKWebView] {
        window?.descendants(of: WKWebView.self) ?? []
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        await layoutSettles(window!, within: .seconds(8), until: condition)
    }

    /// Waits for the page's words, however its paragraphs break them.
    private func text(in web: WKWebView, becomes expected: String) async -> Bool {
        var last = ""
        for _ in 0..<160 {
            let text = (try? await web.evaluateJavaScript("document.body?.innerText ?? ''")) as? String ?? ""
            last = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            if last == expected { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Expected \"\(expected)\", the page reads \"\(last)\"")
        return false
    }

    private func capture(_ name: String) {
        guard let window else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
