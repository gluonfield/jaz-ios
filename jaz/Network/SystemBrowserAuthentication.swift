import AuthenticationServices
import UIKit

enum BrowserAuthenticationError: LocalizedError, Equatable {
    case cannotStart
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .cannotStart:
            "The sign-in browser could not be opened. Please try again."
        case .invalidResponse:
            "The sign-in browser returned an unexpected response."
        }
    }
}

@MainActor
protocol BrowserAuthenticating {
    func authenticate(_ url: URL, callbackURLScheme: String) async throws -> URL
}

@MainActor
final class SystemBrowserAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding, BrowserAuthenticating {
    typealias SessionFactory = @MainActor (
        _ url: URL,
        _ callbackURLScheme: String,
        _ completionHandler: @escaping ASWebAuthenticationSession.CompletionHandler
    ) -> ASWebAuthenticationSession

    let prefersEphemeralWebBrowserSession: Bool
    private let explicitAnchor: ASPresentationAnchor?
    private let sessionFactory: SessionFactory
    private var activeAnchor: ASPresentationAnchor?
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?

    init(
        anchor: ASPresentationAnchor? = nil,
        prefersEphemeralWebBrowserSession: Bool = false,
        sessionFactory: SessionFactory? = nil
    ) {
        self.explicitAnchor = anchor
        self.prefersEphemeralWebBrowserSession = prefersEphemeralWebBrowserSession
        self.sessionFactory = sessionFactory ?? { url, callbackURLScheme, completion in
            ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackURLScheme,
                completionHandler: completion
            )
        }
    }

    func makeSession(
        for url: URL,
        callbackURLScheme: String = ServerDiscovery.oidcCallbackScheme,
        completionHandler: @escaping ASWebAuthenticationSession.CompletionHandler
    ) -> ASWebAuthenticationSession {
        let session = sessionFactory(url, callbackURLScheme, completionHandler)
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = prefersEphemeralWebBrowserSession
        return session
    }

    func authenticate(_ url: URL, callbackURLScheme: String = ServerDiscovery.oidcCallbackScheme) async throws -> URL {
        guard let anchor = explicitAnchor ?? Self.foregroundWindow() else {
            throw BrowserAuthenticationError.cannotStart
        }
        if session != nil || continuation != nil {
            session?.cancel()
            finish(.failure(CancellationError()))
        }
        activeAnchor = anchor
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let session = makeSession(for: url, callbackURLScheme: callbackURLScheme) { url, error in
                    Task { @MainActor in
                        if let error {
                            self.finish(.failure(error))
                        } else if let url {
                            self.finish(.success(url))
                        } else {
                            self.finish(.failure(BrowserAuthenticationError.invalidResponse))
                        }
                    }
                }
                self.session = session
                if !session.start() {
                    finish(.failure(BrowserAuthenticationError.cannotStart))
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.session?.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        activeAnchor ?? explicitAnchor ?? Self.foregroundWindow() ?? ASPresentationAnchor()
    }

    private static func foregroundWindow() -> ASPresentationAnchor? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return active?.windows.first(where: \.isKeyWindow) ?? active?.windows.first
    }

    private func finish(_ result: Result<URL, Error>) {
        let pending = continuation
        continuation = nil
        session = nil
        activeAnchor = nil
        pending?.resume(with: result)
    }
}
