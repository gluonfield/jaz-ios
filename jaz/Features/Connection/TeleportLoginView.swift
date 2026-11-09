import AuthenticationServices
import SwiftUI

struct TeleportLoginView: View {
    let challenge: TeleportAuthentication.Challenge
    @State private var error: String?
    @State private var attempt = UUID()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(challenge.origin.host ?? "").font(.headline)
                if let error {
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try again") { attempt = UUID() }
                } else {
                    ProgressView("Continue in your browser")
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Sign in to Teleport")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { TeleportAuthentication.shared.cancel() }
                }
            }
            .task(id: attempt) { await signIn() }
        }
        .interactiveDismissDisabled()
    }

    private func signIn() async {
        error = nil
        let session = TeleportHandoff.makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let handoff = try TeleportHandoff(origin: challenge.origin)
            try await handoff.checkSupport(using: session)
            guard let window = UIApplication.shared.connectedScenes
                .filter({ $0.activationState == .foregroundActive })
                .compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow)
            else { throw TeleportHandoff.Failure.cannotStart }
            let browser = SystemBrowserAuthentication(anchor: window)
            let callback = try await browser.authenticate(handoff.authorizationURL)
            let cookies = try await handoff.redeem(callback, using: session)
            try Task.checkCancellation()
            _ = TeleportAuthentication.shared.complete(challenge.id, appCookies: cookies)
        } catch {
            if Task.isCancelled { return }
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                TeleportAuthentication.shared.cancel()
            } else {
                self.error = error.localizedDescription
            }
        }
    }
}
