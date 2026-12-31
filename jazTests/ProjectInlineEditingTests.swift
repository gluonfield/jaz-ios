import SwiftUI
import UIKit
import Vision
import XCTest
@testable import jaz

/// A project's page edited in place, pressed the way a person presses it.
@MainActor
final class ProjectInlineEditingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var session: URLSession!
    private var cacheDir: URL!
    private var target = ""
    private var patches: [NSDictionary] = []
    private var window: UIWindow?

    func testDocumentRefreshAndSavePreserveNewerLocalEdits() {
        let draft = ProjectDocumentDraft()
        draft.refresh(from: ProjectDocument(bodyMD: "Initial", version: "1"))
        draft.text = "Draft"
        draft.refresh(from: ProjectDocument(bodyMD: "Remote edit", version: "2"))
        XCTAssertEqual(draft.saved?.version, "1")
        XCTAssertEqual(draft.text, "Draft")

        draft.text = "Draft with newer edits"
        draft.finishSave(ProjectDocument(bodyMD: "Draft", version: "3"), submitted: "Draft")
        XCTAssertEqual(draft.saved?.version, "3")
        XCTAssertEqual(draft.text, "Draft with newer edits")
        XCTAssertTrue(draft.isDirty)
    }

    override func setUp() async throws {
        suiteName = "ProjectInlineEditingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudParityURLProtocol.self]
        session = URLSession(configuration: config)
        cacheDir = URL.temporaryDirectory.appending(path: suiteName)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        target = "https://\(UUID().uuidString.lowercased()).project-editing.invalid"
        patches = []
    }

    override func tearDown() async throws {
        // The page keeps a live stream open, so it goes before its server does.
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        BackendSettings(defaults: defaults).setToken(nil, for: target)
        CloudParityURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: cacheDir)
        AccessibilityAutomation.restore()
    }

    func testRenamingFromTheTitleSavesOnceWhenEditingEndsAndTheBadgesOpenTheSettings() async throws {
        let window = try await openProject(role: "admin")
        try picture(window, "manager")

        let bar = try XCTUnwrap(window.descendants(of: UINavigationBar.self).first)
        let title = bar.convert(CGPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: window)
        let openedTitle = await SyntheticFinger.tap(title, in: window)
        XCTAssertTrue(openedTitle)
        let rename = await menuItem("Rename", in: window)
        try picture(window, "manager-title-menu")
        XCTAssertEqual(window.descendants(of: UILabel.self).filter { $0.text == "Rename" && $0.window != nil }.count, 1)
        let chosen = await SyntheticFinger.tap(center(of: try XCTUnwrap(rename, "The title's menu has no Rename"), in: window), in: window)
        XCTAssertTrue(chosen)

        var field: UITextField?
        let editing = await settles(within: .seconds(3)) {
            field = window.descendants(of: UITextField.self).first { $0.isFirstResponder }
            return field != nil
        }
        XCTAssertTrue(editing, "Rename did not put the title into editing")
        let name = try XCTUnwrap(field)
        name.selectAll(nil)
        for letter in "Pumps and valves" {
            name.insertText(String(letter))
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(600))
        try picture(window, "manager-renaming")
        XCTAssertEqual(patches, [], "Typing a name must not save it")

        _ = name.delegate?.textFieldShouldReturn?(name)
        if name.isFirstResponder {
            name.resignFirstResponder()
        }
        let saved = await settles(within: .seconds(3)) { !self.patches.isEmpty && bar.topItem?.title == "Pumps and valves" }
        XCTAssertTrue(saved, "Ending the rename saved \(patches) and shows \(bar.topItem?.title ?? "")")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(patches, [["name": "Pumps and valves"]], "A rename saves once, and only the name")
        try picture(window, "manager-renamed")

        let badge = try point(of: "Specific people", in: window)
        let openedBadges = await SyntheticFinger.tap(badge, in: window)
        XCTAssertTrue(openedBadges)
        let access = await menuItem("Who has access", in: window)
        try picture(window, "manager-badges-menu")
        for row in ["Default model", "Coordinator bot", "People…", "Default environment", "Repositories…", "Delete Project"] {
            let offered = await menuItem(row, in: window)
            XCTAssertNotNil(offered, "The badges' menu has no \(row)")
        }
        let openedAccess = await SyntheticFinger.tap(center(of: try XCTUnwrap(access, "Pressing the badges opened no settings"), in: window), in: window)
        XCTAssertTrue(openedAccess)
        let everyone = await menuItem("Everyone", in: window)
        try picture(window, "manager-access-menu")
        let picked = await SyntheticFinger.tap(center(of: try XCTUnwrap(everyone, "Who has access offers no Everyone"), in: window), in: window)
        XCTAssertTrue(picked)
        let shared = await settles(within: .seconds(3)) { self.patches.count == 2 }
        XCTAssertTrue(shared, "Choosing Everyone saved \(patches)")
        XCTAssertEqual(patches.last, ["visibility": "team"], "Changing access must not resend the people or anything else")
        let shown = try await recognizedText(in: window, showing: "Everyone")
        XCTAssertTrue(shown.contains("Everyone"))
        try picture(window, "manager-shared")
    }

    func testSomeoneWhoCannotManageAProjectReadsItsDetailsAndChangesNothing() async throws {
        let window = try await openProject(role: "member")
        let words = try await recognizedText(in: window, showing: "Builds")
        try picture(window, "member")
        for detail in ["Bids and drawings", "Specific people", "claude-opus-5-5", "Builds"] {
            XCTAssertTrue(words.contains(detail), "A member must still read \(detail); the page shows \(words)")
        }
        XCTAssertEqual(window.descendants(of: UITextField.self).count + window.descendants(of: UITextView.self).count, 0, "A member has nothing to type into")

        let bar = try XCTUnwrap(window.descendants(of: UINavigationBar.self).first)
        XCTAssertNil(bar.topItem?.renameDelegate)
        XCTAssertNil(bar.topItem?.titleMenuProvider, "A member's title must not draw a menu chevron")
        let title = bar.convert(CGPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: window)
        _ = await SyntheticFinger.tap(title, in: window)
        let rename = await menuItem("Rename", in: window)
        try picture(window, "member-title-pressed")
        XCTAssertNil(rename, "A member must not be offered Rename")
        XCTAssertFalse(window.descendants(of: UILabel.self).contains { $0.text == "Delete Project" && $0.window != nil })

        _ = await SyntheticFinger.tap(try point(of: "Builds", in: window), in: window)
        let settings = await menuItem("Default model", in: window)
        XCTAssertNil(settings, "A member's badges must not open the settings")

        // The badge is a SwiftUI button, which answers a press the way VoiceOver makes one.
        let pressed = await window.activate("Specific people")
        XCTAssertTrue(pressed, "A member's access badge is not a control")
        let people = try await recognizedText(in: window, showing: "Bob Example")
        try picture(window, "member-people")
        XCTAssertTrue(people.contains("Bob Example"), "A member can see who the project is shared with; the page shows \(people)")
        XCTAssertEqual(patches, [])
    }

    private func openProject(role: String) async throws -> UIWindow {
        var name = "Pumps"
        var visibility = "selected"
        CloudParityURLProtocol.handler = { request in
            let project = """
            {"id":"prj","name":"\(name)","description":"Bids and drawings","role":"\(role)","visibility":"\(visibility)",\
            "default_model":"claude/claude-opus-5-5","default_environment_id":"env_builds","created_by":"usr_owner",\
            "members":[{"user_id":"usr_2","email":"bob@example.invalid","display_name":"Bob Example","role":"member"}]}
            """
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/auth/me"):
                return (200, "application/json", #"{"user_id":"usr_me","org_id":"org_1","org_name":"Workspace","email":"me@example.invalid","role":"member"}"#)
            case ("GET", "/v1/spaces"):
                return (200, "application/json", #"{"spaces":[\#(project)]}"#)
            case ("GET", "/v1/spaces/prj"):
                return (200, "application/json", project)
            case ("GET", "/v1/environments"):
                return (200, "application/json", #"{"environments":[{"id":"env_builds","name":"Builds","visibility":"org"}]}"#)
            case ("PATCH", "/v1/spaces/prj"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? NSDictionary)
                self.patches.append(body)
                name = body["name"] as? String ?? name
                visibility = body["visibility"] as? String ?? visibility
                return (200, "application/json", """
                {"id":"prj","name":"\(name)","description":"Bids and drawings","role":"\(role)","visibility":"\(visibility)",\
                "default_model":"claude/claude-opus-5-5","default_environment_id":"env_builds","created_by":"usr_owner"}
                """)
            default:
                return (200, "application/json", "{}")
            }
        }
        let services = AppServices(defaults: defaults, session: session, cacheFileURL: cacheDir.appending(path: "cache.sqlite"))
        services.backendSettings.setToken("cloud-jwt", for: target)
        services.backendSettings.upsertEndpoint(url: target, label: "Cloud", mode: .cloud)
        let failure = await services.connect(rawURL: target)
        XCTAssertNil(failure)
        await services.projects.refresh()

        let page = NavigationStack {
            ProjectDetailView(projectID: "prj")
        }
        .environment(services: services)
        let (window, _) = try showInWindow(page, size: CGSize(width: 393, height: 852))
        self.window = window
        _ = await layoutSettles(window, within: .seconds(2)) { !window.descendants(of: UINavigationBar.self).isEmpty }
        _ = try await recognizedText(in: window, showing: "Builds")
        return window
    }

    /// A row of the open menu, once the menu has stopped moving.
    private func menuItem(_ title: String, in window: UIWindow) async -> UIView? {
        var label: UIView?
        var place: CGPoint?
        _ = await settles(within: .seconds(2)) {
            label = window.descendants(of: UILabel.self).first { $0.text == title && $0.window != nil && !$0.isHidden }
            let last = place
            place = label.map { self.center(of: $0, in: window) }
            return place != nil && place == last
        }
        return label
    }

    private func center(of view: UIView, in window: UIWindow) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window)
    }

    /// Where the window draws some words, for a finger to press them there.
    private func point(of words: String, in window: UIWindow) throws -> CGPoint {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try XCTUnwrap(window.picture().cgImage)).perform([request])
        let found = request.results?.first { $0.topCandidates(1).first?.string.contains(words) == true }
        let box = try XCTUnwrap(found, "The page does not show \(words)").boundingBox
        return CGPoint(x: box.midX * window.bounds.width, y: (1 - box.midY) * window.bounds.height)
    }

    private func picture(_ window: UIWindow, _ name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["JAZ_PARITY_SCREENSHOT_DIR"] else { return }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(window.picture().pngData()).write(to: folder.appending(path: "project-\(name).png"))
    }
}
