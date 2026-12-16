import XCTest
@testable import jaz

@MainActor
final class ArtifactWidgetTests: XCTestCase {
    func testIssuedWidgetUsesOnlyItsOwnTicketAndDisplayedRevision() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubBackendURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            StubBackendURLProtocol.handler = nil
        }
        let client = APIClient(baseURL: "https://widgets.invalid", token: "root", session: session)
        let api = PublishedAppsAPI(client: client)
        let id = "2bdki20fu0jrdg4veztiwtbttc"
        let payload = """
        {"snapshot":{"id":"\(id)","title":"Reading","bundle":"736fdf2313bd6a8679e8eb169cbdde21d26f6ec5df713a10b7ba9802efa21baa",
         "widget":{"format":"jaz-widget/1","unit":"min","value":30,"goal":45,"step":5,"history":[25,45,20,50,35,60,45]},
         "revision":0},"ticket":"widget","expires":4102444800}
        """
        StubBackendURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            if request.url?.path == "/v1/apps/\(id)/widget" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer root")
                return (200, Data(payload.utf8))
            }
            XCTAssertEqual(request.url?.path, "/app-widget")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Jaz-Widget-Ticket"), "widget")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"rev-0\"")
            return (412, Data())
        }
        let source = try await api.widget(id, installation: "phone")
        XCTAssertEqual(source.snapshot.widget.step, 5)
        XCTAssertEqual(JazDeepLink.parse(try XCTUnwrap(source.link)), .publishedApp(id))
        do {
            _ = try await source.fetch(increment: source.snapshot.revision, session: session)
            XCTFail("A stale tap cannot report a successful increment")
        } catch URLError.resourceUnavailable {}
    }
}
