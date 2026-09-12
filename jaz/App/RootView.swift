import SwiftUI

struct RootView: View {
    @Environment(ConnectionStore.self) private var connection

    var body: some View {
        ZStack {
            JazTheme.bg.ignoresSafeArea()
            switch connection.status {
            case .checking:
                CheckingView()
                    .transition(.opacity)
            case .connected:
                AppShellView()
                    .transition(.opacity)
            case .unpaired, .failed:
                LaunchView()
                    .transition(.opacity)
            case let .pairingPending(pairingID, deviceID):
                PairingWaitView(pairingID: pairingID, deviceID: deviceID)
                    .transition(.opacity)
            }
            ToastHost()
                .zIndex(10)
        }
        .animation(.easeInOut(duration: 0.22), value: statusKey)
    }

    private var statusKey: String {
        switch connection.status {
        case .checking: "checking"
        case .connected: "connected"
        case .unpaired: "unpaired"
        case .failed: "failed"
        case .pairingPending: "pairingPending"
        }
    }
}

private struct CheckingView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var showEscape = false

    var body: some View {
        VStack(spacing: 14) {
            Circle()
                .fill(JazTheme.primary)
                .frame(width: 10, height: 10)
                .opacity(pulse ? 1 : 0.35)
                .scaleEffect(pulse ? 1.1 : 0.9)
            Text("Connecting")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(JazTheme.ink3)
            if showEscape {
                Button {
                    connection.signOut()
                } label: {
                    Text("Use a different server")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(JazTheme.primary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
        .task {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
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
        .environment(services.connection)
        .environment(services.feed)
        .environment(services.toasts)
}
