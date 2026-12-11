import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class CloudLocalUIParityTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var session: URLSession!
    private var targets: [String] = []

    override func setUp() async throws {
        suiteName = "CloudLocalUIParityTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudParityURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() async throws {
        let settings = BackendSettings(defaults: defaults)
        for target in targets {
            settings.setToken(nil, for: target)
        }
        session.invalidateAndCancel()
        CloudParityURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testCloudAndLocalChatsAndNewChatRenderParityInLightAndDarkMode() async throws {
        let screenshotDir = ProcessInfo.processInfo.environment["JAZ_PARITY_SCREENSHOT_DIR"]
        let cloudURL = freshTarget()
        let localURL = freshTarget()

        CloudParityURLProtocol.handler = { request in
            let host = request.url?.host ?? ""
            let path = request.url?.path ?? ""
            if host == URL(string: cloudURL)?.host {
                switch path {
                case "/v1/auth/me":
                    return (200, "application/json", #"{"user_id":"u1","org_id":"o1","org_name":"Workspace","email":"member@example.invalid","role":"admin"}"#)
                case "/v1/spaces":
                    return (200, "application/json", #"{"spaces":[{"id":"spc_eng","name":"Engineering","visibility":"team"}]}"#)
                case "/v1/threads":
                    return (200, "application/json", #"""
                    {
                      "threads": [
                        {"id":"thr_pin","title":"Launch Checklist","status":"idle","pinned":true,"updated_at":"2026-11-28T10:30:00Z"},
                        {"id":"thr_eng","space_id":"spc_eng","title":"Backend API Parity","status":"running","updated_at":"2026-11-28T10:25:00Z"},
                        {"id":"a1b2c3d4-e5f6-4789-abcd-0123456789ef","title":"","status":"idle","unread":true,"updated_at":"2026-11-28T10:20:00Z"}
                      ]
                    }
                    """#)
                case "/v1/models":
                    return (200, "application/json", #"""
                    {
                      "models": [
                        {
                          "profile_id": "acp:claude",
                          "provider": "claude_oauth",
                          "agent": "claude",
                          "display_name": "Claude",
                          "default_model": "claude-opus-5-5",
                          "default_effort": "high",
                          "models": [
                            {"value": "claude-opus-5-5", "label": "Opus 5.5", "reasoning": {"status": "ready", "efforts": ["low", "medium", "high", "max"], "default_effort": "high"}}
                          ]
                        },
                        {
                          "profile_id": "openai",
                          "provider": "openai",
                          "display_name": "OpenAI",
                          "default_model": "gpt-6.2-sol",
                          "default_effort": "high",
                          "models": [
                            {"value": "gpt-6.2-sol", "label": "GPT-6.2 Sol", "reasoning": {"status": "ready", "efforts": ["low", "medium", "high", "xhigh"], "default_effort": "high"}}
                          ]
                        }
                      ]
                    }
                    """#)
                case "/v1/mcp/apps":
                    return (200, "application/json", #"{"entrypoints":[]}"#)
                case "/v1/skills":
                    return (200, "application/json", #"{"skills":[]}"#)
                default:
                    return (200, "application/json", #"{}"#)
                }
            } else {
                switch path {
                case "/health":
                    return (200, "application/json", #"{"ok":true,"auth_required":false}"#)
                case "/v1/projects":
                    return (200, "application/json", #"{"projects":[{"name":"Engineering","path":"/work/eng","git":true}]}"#)
                case "/v1/sessions":
                    return (200, "application/json", #"""
                    {
                      "sessions": [
                        {"id":"loc_pin","slug":"launch","title":"Launch Checklist","status":"idle","pinned":true,"runtime":"acp","created_at":"2026-11-28T10:00:00Z","updated_at":"2026-11-28T10:30:00Z","last_attention_at":"2026-11-28T10:30:00Z"},
                        {"id":"loc_eng","slug":"api","title":"Backend API Parity","status":"running","runtime":"acp","runtime_ref":{"type":"acp","agent":"claude","project_path":"/work/eng"},"created_at":"2026-11-28T10:00:00Z","updated_at":"2026-11-28T10:25:00Z","last_attention_at":"2026-11-28T10:25:00Z"},
                        {"id":"loc_rec","slug":"chat-1234","status":"idle","unread":true,"runtime":"acp","created_at":"2026-11-28T10:20:00Z","updated_at":"2026-11-28T10:20:00Z","last_attention_at":"2026-11-28T10:20:00Z"}
                      ]
                    }
                    """#)
                case "/v1/settings/agents":
                    return (200, "application/json", #"""
                    {
                      "agents": ["claude", "codex"],
                      "acp": {
                        "claude": {"enabled": true, "model": "claude-opus-5-5", "reasoning_effort": "high"},
                        "codex": {"enabled": true, "model": "gpt-6.2-sol", "reasoning_effort": "high"}
                      },
                      "acp_options": {
                        "claude": {
                          "models": [{"value": "claude-opus-5-5", "label": "Opus 5.5", "reasoning": {"status": "ready", "efforts": ["low", "medium", "high", "max"], "default_effort": "high"}}]
                        }
                      }
                    }
                    """#)
                case "/v1/feed":
                    return (200, "application/json", #"{"items":[]}"#)
                case "/v1/mcp/apps":
                    return (200, "application/json", #"{"entrypoints":[]}"#)
                case "/v1/plugins":
                    return (200, "application/json", #"{"plugins":[]}"#)
                case "/v1/skills":
                    return (200, "application/json", #"{"skills":[]}"#)
                default:
                    return (200, "application/json", #"{}"#)
                }
            }
        }

        let size = CGSize(width: 393, height: 852)

        let cloudServices = AppServices(defaults: defaults, session: session)
        cloudServices.backendSettings.setToken("cloud-jwt", for: cloudURL)
        cloudServices.backendSettings.upsertEndpoint(url: cloudURL, label: "Cloud", mode: .cloud)
        let cloudErr = await cloudServices.connection.connect(rawURL: cloudURL)
        XCTAssertNil(cloudErr)
        await cloudServices.cloudWorkspace.refreshSpaces()
        await cloudServices.sessions.refreshSessions()
        await cloudServices.sessions.loadMetadata()

        let localDefaults = UserDefaults(suiteName: "\(suiteName!).local")!
        defer { localDefaults.removePersistentDomain(forName: "\(suiteName!).local") }
        let localServices = AppServices(defaults: localDefaults, session: session)
        localServices.backendSettings.upsertEndpoint(url: localURL, label: "Local", mode: .local)
        let localErr = await localServices.connection.connect(rawURL: localURL)
        XCTAssertNil(localErr)
        await localServices.sessions.refreshSessions()
        await localServices.sessions.loadMetadata()

        for (schemeName, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let cloudChats = makeHostedThreadList(services: cloudServices).preferredColorScheme(scheme)
            let (cw, _) = try showInWindow(cloudChats, size: size)
            defer { cw.isHidden = true }
            _ = await layoutSettles(cw, within: .seconds(1)) { cw.bounds.height > 0 }
            let cloudText = try recognizedText(in: cw)
            XCTAssertTrue(cloudText.contains("Pinned"), "Cloud chats must show Pinned section")
            XCTAssertTrue(cloudText.contains("Engineering"), "Cloud chats must show Engineering space section")
            XCTAssertTrue(cloudText.contains("Recent"), "Cloud chats must show Recent section")
            XCTAssertFalse(cloudText.contains("a1b2c3d4"), "Cloud chats must never show raw UUID")
            XCTAssertTrue(cw.trailingBarSymbols.contains("arrow.up.arrow.down"), "Cloud chats must have the same Sort toolbar menu as Local")
            if let screenshotDir {
                try saveScreenshot(of: cw, to: screenshotDir, name: "cloud-chats-\(schemeName).png")
            }

            let localChats = makeHostedThreadList(services: localServices).preferredColorScheme(scheme)
            let (lw, _) = try showInWindow(localChats, size: size)
            defer { lw.isHidden = true }
            _ = await layoutSettles(lw, within: .seconds(1)) { lw.bounds.height > 0 }
            XCTAssertTrue(lw.trailingBarSymbols.contains("arrow.up.arrow.down"))
            if let screenshotDir {
                try saveScreenshot(of: lw, to: screenshotDir, name: "local-chats-\(schemeName).png")
            }

            let cloudNewChat = makeHostedNewChat(services: cloudServices).preferredColorScheme(scheme)
            let (nw, _) = try showInWindow(cloudNewChat, size: size)
            defer { nw.isHidden = true }
            _ = await layoutSettles(nw, within: .seconds(1)) { nw.bounds.height > 0 }
            let newChatText = try recognizedText(in: nw)
            XCTAssertTrue(newChatText.contains("Claude"), "Cloud New Chat must show real profile display name")
            XCTAssertTrue(newChatText.contains("Opus 5.5"), "Cloud New Chat must show decoded model label")
            XCTAssertFalse(newChatText.lowercased().contains("unexpected type"), "Cloud New Chat must not show decoding error")
            if let screenshotDir {
                try saveScreenshot(of: nw, to: screenshotDir, name: "cloud-new-chat-\(schemeName).png")
            }
        }
    }

    private func makeHostedThreadList(services: AppServices) -> some View {
        NavigationStack {
            ThreadListView()
        }
        .environment(services)
        .environment(services.preferences)
        .environment(services.connection)
        .environment(services.projects)
        .environment(services.cloudWorkspace)
        .environment(services.appLibrary)
        .environment(services.sessions)
        .environment(services.feed)
        .environment(services.apps)
        .environment(services.plugins)
        .environment(services.bots)
        .environment(services.navigation)
        .environment(services.toasts)
    }

    private func makeHostedNewChat(services: AppServices) -> some View {
        NavigationStack {
            NewChatView(sharedPhotos: SharedPhotoDraft())
        }
        .environment(services)
        .environment(services.preferences)
        .environment(services.connection)
        .environment(services.projects)
        .environment(services.cloudWorkspace)
        .environment(services.sessions)
        .environment(services.navigation)
        .environment(services.workspaceFiles)
        .environment(services.skills)
        .environment(services.toasts)
    }

    private func saveScreenshot(of window: UIWindow, to directory: String, name: String) throws {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData())
        try data.write(to: dirURL.appending(path: name))
    }

    private func freshTarget() -> String {
        let target = "https://\(UUID().uuidString.lowercased()).cloudparity.invalid"
        targets.append(target)
        return target
    }
}
