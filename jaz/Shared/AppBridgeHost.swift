import Foundation
import Observation
import SwiftUI
import WebKit

/// Answers a published app's `window.jaz`: its own storage, AI completions
/// and the tools it was published with. The server enforces what the app may
/// do; a write to storage everyone shares also waits for the person's yes.
@MainActor
@Observable
final class AppBridgeHost: NSObject, WKScriptMessageHandlerWithReply {
    static let handlerName = "jazAppBridge"

    let app: PublishedApp
    /// The script that gives the page `window.jaz`, built when a page first needs it.
    @ObservationIgnored private(set) lazy var script = Self.script(
        capabilities: app.capabilities ?? [],
        allowedTools: app.allowedTools ?? []
    )
    /// Whether a shared write waits for the person's answer.
    var asksSharedWrite: Bool { !sharedWriteWaiters.isEmpty }

    private let repository: (any AppLibraryRepository)?
    private let defaults: UserDefaults
    private var sharedWriteWaiters: [CheckedContinuation<Bool, Never>] = []

    private var sharedWriteKey: String { "appSharedWriteAllowed.\(app.id)" }

    init(app: PublishedApp, repository: (any AppLibraryRepository)?, defaults: UserDefaults = .standard) {
        self.app = app
        self.repository = repository
        self.defaults = defaults
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard ArtifactWebView.isDocumentFrame(message.frameInfo),
              let body = message.body as? [String: Any],
              let method = body["method"] as? String,
              case let .object(params)? = (body["params"] as? String).flatMap(JSONValue.init(text:))
        else { return (nil, "Malformed window.jaz call") }
        do {
            return (try await answer(method: method, params: params), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// The JSON text a `window.jaz` call resolves with.
    func answer(method: String, params: [String: JSONValue]) async throws -> String {
        let call = try AppBridgeCall(method: method, params: params, app: app)
        if call.writesSharedStorage, !(await allowsSharedWrite()) {
            throw AppBridgeError.sharedWriteDeclined
        }
        guard let repository else { throw APIError.missingRepository }
        return String(decoding: try await repository.publishedApps.bridge(appID: app.id, call), as: UTF8.self)
    }

    /// One yes covers the app from then on, as on desktop.
    private func allowsSharedWrite() async -> Bool {
        if defaults.bool(forKey: sharedWriteKey) {
            return true
        }
        return await withCheckedContinuation { sharedWriteWaiters.append($0) }
    }

    func answerSharedWrite(_ allowed: Bool) {
        if allowed {
            defaults.set(true, forKey: sharedWriteKey)
        }
        let waiters = sharedWriteWaiters
        sharedWriteWaiters = []
        for waiter in waiters {
            waiter.resume(returning: allowed)
        }
    }

    /// Desktop's `window.jaz` (`lib/appBridge.ts`), asking the app where
    /// desktop asks its parent frame. A page drawn without a host, such as a
    /// library preview, gets no answer: nothing is stored, called or spent.
    static func script(capabilities: [String], allowedTools: [String]) -> String {
        let encoder = JSONEncoder()
        let declared = (try? encoder.encode(capabilities)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        let tools = (try? encoder.encode(allowedTools)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        (() => {
          const host = window.webkit?.messageHandlers?.\(handlerName);
          const callHost = (method, params) => host
            ? host.postMessage({ method, params: JSON.stringify(params || {}) }).then(
                (answer) => JSON.parse(answer),
                (error) => { throw new Error(String(error?.message || error)); }
              )
            : new Promise(() => {});
          const storage = {
            get: (key, opts) => callHost('storage.get', { key, shared: Boolean(opts && opts.shared) }),
            set: (key, value, opts) => callHost('storage.set', {
              key,
              value: typeof value === 'string' ? value : JSON.stringify(value),
              shared: Boolean(opts && opts.shared),
              expectedRevision: opts && typeof opts.expectedRevision === 'number' ? opts.expectedRevision : undefined,
            }),
            delete: (key, opts) => callHost('storage.delete', {
              key,
              shared: Boolean(opts && opts.shared),
              expectedRevision: opts && typeof opts.expectedRevision === 'number' ? opts.expectedRevision : undefined,
            }),
            list: (opts) => callHost('storage.list', {
              prefix: opts && typeof opts.prefix === 'string' ? opts.prefix : '',
              shared: Boolean(opts && opts.shared),
            }),
          };
          const ai = {
            complete: (input) => callHost('ai.complete', typeof input === 'string' ? { prompt: input } : (input || {})),
          };
          const tools = {
            call: (tool, args, alias) => callHost('tools.call', { tool, arguments: args || {}, alias: alias || '' }),
          };
          const desktop = {
            notify: (title, body) => callHost('desktop.notify', { title, body }),
            setAlwaysOnTop: (enabled) => callHost('desktop.setAlwaysOnTop', { enabled: Boolean(enabled) }),
            fs: {
              pickFolder: () => callHost('desktop.fs.pickFolder', {}),
              list: (folder, relPath) => callHost('desktop.fs.list', { folder, relPath: relPath || '' }),
              read: (folder, relPath) => callHost('desktop.fs.read', { folder, relPath }),
              write: (folder, relPath, content) => callHost('desktop.fs.write', { folder, relPath, content }),
            },
          };
          window.jaz = Object.assign(window.jaz || {}, {
            version: 2,
            capabilities: \(ArtifactDocumentBuilder.inlineJSON(declared)),
            allowedTools: \(ArtifactDocumentBuilder.inlineJSON(tools)),
            storage,
            ai,
            tools,
            desktop,
            resolveAsset: (path) => callHost('resolveAsset', { path }),
          });
        })();
        """
    }
}

extension View {
    /// Asks the person before an app writes to storage everyone shares, and
    /// declines for them when the app's view goes away. A page without a
    /// host never asks.
    func confirmsSharedWrites(of bridge: AppBridgeHost?) -> some View {
        modifier(SharedWriteConfirmation(bridge: bridge))
    }
}

private struct SharedWriteConfirmation: ViewModifier {
    let bridge: AppBridgeHost?

    func body(content: Content) -> some View {
        content
            .alert(
                "Write to shared app storage?",
                isPresented: Binding(
                    get: { bridge?.asksSharedWrite == true },
                    set: { asking in
                        if !asking {
                            bridge?.answerSharedWrite(false)
                        }
                    }
                )
            ) {
                Button("Allow shared writes") {
                    bridge?.answerSharedWrite(true)
                }
                Button("Cancel", role: .cancel) {
                    bridge?.answerSharedWrite(false)
                }
            } message: {
                Text("“\(bridge?.app.title ?? "")” wants to save data to shared storage. Anything written there is visible to everyone who has access to this app.")
            }
            .onDisappear {
                bridge?.answerSharedWrite(false)
            }
    }
}
