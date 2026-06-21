import SwiftUI

struct PairingWaitView: View {
    @Environment(ConnectionStore.self) private var connection

    var pairingID: String
    var deviceID: String

    var body: some View {
        ZStack {
            JazTheme.bg.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                VStack(spacing: 22) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(JazTheme.ink)

                    VStack(spacing: 8) {
                        Text("Waiting for approval")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Text("Open Jaz on one of your other paired devices and approve this request to finish pairing this iPhone.")
                            .font(.system(size: 14))
                            .foregroundStyle(JazTheme.ink3)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }

                    VStack(spacing: 6) {
                        Text("Pairing code")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                            .tracking(0.8)
                        Text(shortPairingCode)
                            .font(.system(size: 18, weight: .semibold, design: .monospaced))
                            .foregroundStyle(JazTheme.ink)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(
                                Capsule().fill(JazTheme.surface)
                            )
                    }
                    .padding(.top, 6)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: 420)

                Spacer()

                Button {
                    connection.cancelPairing()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Capsule().fill(JazTheme.surface))
                        .overlay(
                            Capsule().strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
                        )
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
            }
        }
    }

    private var shortPairingCode: String {
        let stripped = pairingID
            .replacingOccurrences(of: "pair_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        let chars = Array(stripped.prefix(8))
        return chars.isEmpty ? pairingID : String(chars)
    }
}
