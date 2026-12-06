import AuthenticationServices
import SwiftUI

struct TeleportLoginView: View {
    let challenge: TeleportAuthentication.Challenge
    var makeDiscoverySession = TeleportDirectLogin.makeSession
    @State private var discoveryAttempt = 0
    @State private var user = ""
    @State private var password = ""
    @State private var proxy: TeleportDirectLogin?
    @State private var error: String?
    @State private var status = ""
    @State private var running = false
    @State private var loginTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(challenge.origin.host ?? "").font(.headline)
                    if let proxy {
                        Text("Sign in at " + (proxy.proxy.host ?? "")).font(.subheadline).foregroundStyle(.secondary)
                        TextField("Teleport username", text: $user)
                            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Teleport password", text: $password).textContentType(.password)
                        Button("Continue with Browser MFA") {
                            loginTask = Task { await signIn(proxy) }
                        }
                        .disabled(running || user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                    }
                } footer: {
                    Text("WebAuthn opens on your Teleport website. Your password is used once and is not saved.")
                }
                if running {
                    ProgressView(status)
                } else if proxy == nil && error == nil {
                    ProgressView("Finding Teleport…")
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                    if proxy == nil {
                        Button("Retry") {
                            self.error = nil
                            discoveryAttempt += 1
                        }
                    }
                }
            }
            .navigationTitle("Sign in to Teleport")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        loginTask?.cancel()
                        TeleportAuthentication.shared.cancel()
                    }
                }
            }
            .task(id: discoveryAttempt) { await discover() }
            .onDisappear { loginTask?.cancel() }
        }
        .interactiveDismissDisabled()
    }

    private func discover() async {
        let session = makeDiscoverySession()
        defer { session.invalidateAndCancel() }
        do {
            let discovered = try await TeleportDirectLogin.discover(origin: challenge.origin, session: session)
            try Task.checkCancellation()
            proxy = discovered
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func signIn(_ login: TeleportDirectLogin) async {
        running = true
        error = nil
        status = "Requesting Browser MFA…"
        let username = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = TeleportDirectLogin.makeSession()
        defer { session.invalidateAndCancel(); running = false; password = "" }
        do {
            let loopback = try TeleportLoopback()
            defer { loopback.stop() }
            let callback = try await loopback.start()
            let url = try await login.begin(user: username, password: password, callback: callback, session: session)
            password = ""
            guard let window = UIApplication.shared.connectedScenes
                .filter({ $0.activationState == .foregroundActive })
                .compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow)
            else { throw TeleportDirectLogin.Failure.cannotStart }
            status = "Continue in your browser"
            let browser = SystemBrowserAuthentication(anchor: window)
            let result = try await browser.authenticate(url)
            let assertion = try loopback.verify(result)
            status = "Verifying application session…"
            let cookies = try await login.finish(user: username, assertion: assertion, session: session)
            try Task.checkCancellation()
            _ = TeleportAuthentication.shared.complete(challenge.id, appCookies: cookies)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
