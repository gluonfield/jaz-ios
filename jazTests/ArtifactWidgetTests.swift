import SwiftUI
import WidgetKit
import XCTest
@testable import jaz

@MainActor
final class ArtifactWidgetTests: XCTestCase {
    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubBackendURLProtocol.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { @MainActor in
            session.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }
        return session
    }

    func testIssuedWidgetUsesOnlyItsOwnTicketAndDisplayedRevision() async throws {
        let session = stubSession()
        let client = APIClient(baseURL: "https://widgets.invalid", token: "root", session: session)
        let api = PublishedAppsAPI(client: client)
        let id = "fcl73z0p368rtfv5vdfudh1cqi"
        // Cloud handler response reduced to the small layout, with a test ticket and expiry.
        let payload = """
        {"snapshot":{"id":"\(id)","title":"Focus","bundle":"3fd3cf987c342f014df4039c54bbf0fbd8e197208b05996a60dbab4e635515eb",
         "widget":{"format":"jaz-widget/2","fields":{"minutes":{"kind":"counter","initial":30,"max":60,"step":5}},
                   "small":{"type":"vstack","children":[{"type":"metric","field":"minutes","unit":"/ 60 min"},
                            {"type":"button","action":"increment","text":"+5 min","field":"minutes"}]}},
         "revision":0,"state":{"minutes":30}},"ticket":"widget","expires":4102444800}
        """
        StubBackendURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            if request.url?.path == "/v1/apps/\(id)/widget" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer root")
                return (200, Data(payload.utf8))
            }
            XCTAssertEqual(request.url?.path, "/app-widget")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Widget-Ticket"), "widget")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"rev-0\"")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Widget-Action"), "increment")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Widget-Field"), "minutes")
            return (412, Data())
        }
        let source = try await api.widget(id, installation: "phone")
        let root = source.snapshot.widget.root(for: .systemLarge)
        let metric = try XCTUnwrap(root.children?.first)
        let button = try XCTUnwrap(root.children?.last)
        XCTAssertEqual(source.snapshot.value(metric), 30)
        var displayed = source.snapshot
        displayed.state = ["minutes": 58]
        XCTAssertFalse(displayed.canTap(.increment, field: "minutes"))
        XCTAssertFalse(displayed.canTap(.decrement, field: "minutes"))
        do {
            _ = try await source.fetch(.init(field: "minutes", action: .decrement, revision: 0), session: session)
            XCTFail("A counter without a decrement control cannot issue that intent")
        } catch URLError.userAuthenticationRequired {}
        displayed.state = ["minutes": 30]
        XCTAssertTrue(displayed.canTap(.increment, field: "minutes"))
        displayed.readOnly = true
        XCTAssertFalse(displayed.canTap(.increment, field: "minutes"))
        XCTAssertEqual(JazDeepLink.parse(try XCTUnwrap(source.link)), .publishedApp(id))
        do {
            let key = try XCTUnwrap(button.field)
            let action = try XCTUnwrap(button.action)
            _ = try await source.fetch(.init(field: key, action: action, revision: source.snapshot.revision), session: session)
            XCTFail("A stale tap cannot report a successful increment")
        } catch URLError.resourceUnavailable {}
    }

    func testRefreshedBundleCanDisplayButCannotGrantNewActions() async throws {
        let session = stubSession()
        let layout = ArtifactLayout(format: "jaz-widget/2",
                                    small: .init(type: .checkbox, text: "Read", field: "read"),
                                    fields: ["read": .init(kind: .toggle, initial: 0, max: nil, step: nil, choices: nil)],
                                    tool: "sync")
        let original = ArtifactSnapshot(id: "book", title: "Book", bundle: "old", revision: 0,
                                        widget: layout, state: ["read": 0])
        let source = ArtifactSource(installation: "phone", server: try XCTUnwrap(URL(string: "https://widgets.invalid")),
                                    grant: .init(snapshot: original, ticket: "widget", expires: 4102444800))
        XCTAssertTrue(original.canTap(.toggle, field: "read"))
        XCTAssertNil(source.reviewLink, "A tool declaration alone cannot create a review link")
        var refreshed = ArtifactSnapshot(id: "book", title: "Book", bundle: "new", revision: 1,
                                         widget: layout, state: ["read": 1])
        StubBackendURLProtocol.handler = { _ in (200, try JSONEncoder().encode(refreshed)) }
        let result = try await source.fetch(session: session)
        XCTAssertEqual(result.state?["read"], 1)
        XCTAssertFalse(result.canTap(.toggle, field: "read"))
        refreshed.state = ["read": 2]
        do {
            _ = try await source.fetch(session: session)
            XCTFail("Out-of-range state cannot reach the timeline")
        } catch URLError.cannotParseResponse {}
    }

    func testPrivateSubtreesHideTheirContentsAndRetainPublicLabels() throws {
        func pixels(publicLabel: String, privateValue: Int, privateMode: Bool) throws -> Data {
            let root = ArtifactNode(type: .vstack, children: [
                .init(type: .text, text: publicLabel),
                .init(type: .hstack, children: [
                    .init(type: .metric, value: privateValue),
                    .init(type: .sparkline, values: [2, privateValue, 3])
                ], privacySensitive: true)
            ])
            let layout = ArtifactLayout(format: "jaz-widget/2", small: root)
            let snapshot = ArtifactSnapshot(id: "box", title: "Inbox", bundle: "abc", revision: 0, widget: layout)
            let view = ArtifactWidgetView(snapshot: snapshot, sourceID: "phone:box", family: .systemSmall)
                .frame(width: 158, height: 158)
                .redacted(reason: privateMode ? .privacy : [])
            return try XCTUnwrap(ImageRenderer(content: view).uiImage?.pngData())
        }

        let hidden = try pixels(publicLabel: "Inbox", privateValue: 3, privateMode: true)
        XCTAssertEqual(hidden, try pixels(publicLabel: "Inbox", privateValue: 5, privateMode: true))
        XCTAssertNotEqual(hidden, try pixels(publicLabel: "Tasks", privateValue: 3, privateMode: true))
        XCTAssertNotEqual(hidden, try pixels(publicLabel: "Inbox", privateValue: 3, privateMode: false))
    }

    func testWidgetPushRegistrationRetriesAndFiltersSelectionsByInstallationForBothServers() async throws {
        let session = stubSession()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: SystemActionStore.suite))
        let previous = defaults.data(forKey: ArtifactCatalog.kind)
        defer {
            defaults.set(previous, forKey: ArtifactCatalog.kind)
            ArtifactCatalog.clear()
        }
        let client = APIClient(baseURL: "https://widgets.invalid", token: "root", session: session)
        let server = try XCTUnwrap(URL(string: client.baseURL))
        let layout = ArtifactLayout(format: "jaz-widget/2", small: .init(type: .text, text: "Inbox"))
        func source(_ id: String, _ installation: String) -> ArtifactSource {
            let snap = ArtifactSnapshot(id: id, title: "Inbox", bundle: "abc", revision: 0, widget: layout)
            return ArtifactSource(installation: installation, server: server, grant: .init(snapshot: snap, ticket: "widget", expires: 4102444800))
        }
        try ArtifactCatalog.save([source("shown", "phone"), source("hidden", "phone"), source("elsewhere", "tablet")])
        defaults.set(Data(repeating: 0xcd, count: 32), forKey: ArtifactCatalog.kind)
        var calls: [String] = []
        StubBackendURLProtocol.handler = { request in
            calls.append(try XCTUnwrap(request.httpMethod) + " " + (try XCTUnwrap(request.url?.path)))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            XCTAssertEqual(body["widget_token"] as? String, String(repeating: "cd", count: 32))
            XCTAssertEqual(body["widget_apps"] as? [String], ["shown"])
            return (204, Data())
        }
        for mode in [ServerMode.local, .cloud] {
            var attempts = 0
            let registration = PushRegistrationAPI(client: client, mode: mode, installationID: "phone") {
                attempts += 1
                if attempts == 1 { throw URLError(.timedOut) }
                return ["phone:shown", "tablet:elsewhere"]
            }
            try await registration.register(token: String(repeating: "ab", count: 32), environment: "development")
            XCTAssertEqual(attempts, 2)
        }
        XCTAssertEqual(calls, ["PUT /v1/mobile/push", "POST /v1/devices/push"])
    }

    func testUnknownWidgetSelectionDoesNotUnsubscribeButConfirmedEmptyDoes() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: SystemActionStore.suite))
        let previous = defaults.data(forKey: ArtifactCatalog.kind)
        defer { defaults.set(previous, forKey: ArtifactCatalog.kind) }
        defaults.set(Data(repeating: 0xcd, count: 32), forKey: ArtifactCatalog.kind)
        let client = APIClient(baseURL: "https://widgets.invalid", token: "root", session: stubSession())
        var calls = 0
        StubBackendURLProtocol.handler = { request in
            calls += 1
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            XCTAssertNil(body["widget_apps"])
            XCTAssertNil(body["widget_token"])
            return (204, Data())
        }
        for mode in [ServerMode.local, .cloud] {
            calls = 0
            var registration = PushRegistrationAPI(client: client, mode: mode, installationID: "phone") {
                throw URLError(.timedOut)
            }
            let token = String(repeating: "ab", count: 32)
            do {
                try await registration.register(token: token, environment: "development")
                XCTFail("Unknown selections must not be sent as an empty subscription")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .timedOut)
            }
            XCTAssertEqual(calls, 0)
            registration.selectedWidgets = { throw CancellationError() }
            do {
                try await registration.register(token: token, environment: "development")
                XCTFail("Cancellation must not send registration")
            } catch is CancellationError {}
            XCTAssertEqual(calls, 0)
            registration.selectedWidgets = { [] }
            try await registration.register(token: token, environment: "development")
            XCTAssertEqual(calls, 1)
        }
    }
}
