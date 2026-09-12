import SwiftUI

struct PairingWaitView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var pairingID: String
    var deviceID: String

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                JazTheme.bg.ignoresSafeArea()
                ConnectionLandscape()
                    .opacity(geometry.size.height > 650 && !dynamicTypeSize.isAccessibilitySize ? 0.5 : 0)
                    .ignoresSafeArea(.container, edges: .bottom)

                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: 40)
                        content
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 374)
                            .padding(.horizontal, 28)
                        Spacer(minLength: 260)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 28) {
            ConnectionWordmark()
                .frame(width: 210)
                .padding(.bottom, 4)

            VStack(spacing: 12) {
                Text("One more step.")
                    .font(.title.weight(.semibold))
                    .tracking(-0.6)
                    .foregroundStyle(JazTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("Approve this device in Jaz under Settings → Devices. You’ll connect automatically.")
                    .font(.subheadline)
                    .foregroundStyle(JazTheme.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
            }

            VStack(spacing: 14) {
                Text("Pairing request")
                    .font(.subheadline)
                    .foregroundStyle(JazTheme.ink2)
                Text(shortPairingCode)
                    .font(.title2.monospaced().weight(.semibold))
                    .monospacedDigit()
                    .tracking(3)
                    .foregroundStyle(JazTheme.ink)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(JazTheme.primary)
                    Text("Waiting for approval")
                        .font(.footnote)
                        .foregroundStyle(JazTheme.ink2)
                }
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 22))

            Button {
                connection.cancelPairing()
            } label: {
                Text("Cancel pairing")
            }
            .buttonStyle(ConnectionButtonStyle())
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
