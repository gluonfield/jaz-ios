import SwiftUI

struct RootView: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.scenePhase) private var scenePhase
    @State private var teleport = TeleportAuthentication.shared

    var body: some View {
        @Bindable var navigation = services.navigation
        ZStack {
            JazTheme.bg.ignoresSafeArea()
            if let request = services.navigation.primaryVoice {
                VoiceModeView(target: .primaryBot, onResolve: { botID in
                    services.navigation.resolvePrimaryVoice(request.id, botID: botID)
                }) { botID in
                    services.navigation.closePrimaryVoice(request.id, returnTo: botID)
                }
                .id(request.id)
            } else {
                switch connection.status {
                case .checking:
                    CheckingView()
                        .transition(.opacity)
                case .connected:
                    AppShellView()
                        .transition(.opacity)
                case .disconnected, .needsToken, .failed:
                    LaunchView()
                        .transition(.opacity)
                }
            }
            ToastHost()
                .zIndex(10)
        }
        .animation(.easeInOut(duration: 0.22), value: statusKey)
        .overlay(alignment: .top) {
            if connection.status == .connected || connection.status == .checking {
                let foreground = scenePhase != .background
                ConnectingPill(waiting: connection.isConnecting)
                    .task(id: foreground ? connection.recoveryID : nil) {
                        guard foreground else { return }
                        await connection.retryConnection()
                    }
                    .task(id: foreground ? connection.repository.map(ObjectIdentifier.init) : nil) {
                        guard foreground else { return }
                        await connection.monitorNetworkChanges()
                    }
            }
        }
        .sheet(item: $navigation.shortcutDictation) { destination in
            ShortcutDictationView(destination: destination)
        }
        .alert("Could not dictate", isPresented: Binding(
            // The sheet for a bot in another workspace reports its own failures.
            get: { services.dictation.error != nil && navigation.shortcutDictation == nil },
            set: { if !$0 { services.dictation.error = nil } }
        )) {
            Button("OK", role: .cancel) { services.dictation.error = nil }
        } message: {
            Text(services.dictation.error ?? "")
        }
        .sheet(item: Binding(get: { teleport.challenge }, set: { if $0 == nil { teleport.cancel() } })) { challenge in
            TeleportLoginView(challenge: challenge)
        }
        .alert(
            "Connect to Server?",
            isPresented: Binding(
                get: { connection.pendingConnectOrigin != nil },
                set: { if !$0 { services.cancelPendingConnect() } }
            ),
            presenting: connection.pendingConnectOrigin
        ) { origin in
            Button("Connect") {
                Task { await services.confirmPendingConnect(origin) }
            }
            Button("Cancel", role: .cancel) {
                services.cancelPendingConnect()
            }
        } message: { origin in
            if !connection.baseURL.isEmpty && connection.baseURL != origin {
                Text("Switch from \(connection.baseURL) to \(origin)?")
            } else {
                Text("Connect to \(origin)?")
            }
        }
    }

    private var statusKey: String {
        switch connection.status {
        case .checking: "checking"
        case .connected: "connected"
        case .disconnected: "disconnected"
        case .needsToken: "needsToken"
        case .failed: "failed"
        }
    }
}

private struct CheckingView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showEscape = false

    var body: some View {
        ZStack {
            if showEscape {
                Button {
                    services.signOut()
                } label: {
                    Text("Use a different server")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(JazTheme.primary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                showEscape = true
            }
        }
    }
}

#Preview {
    let services = AppServices()
    RootView()
        .environment(services)
        .environment(services.connection)
        .environment(services.feed)
        .environment(services.toasts)
}
