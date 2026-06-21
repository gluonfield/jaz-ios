import SwiftUI

struct LaunchView: View {
    @Environment(ConnectionStore.self) private var connection

    @State private var step: Step = .welcome
    @State private var rawURL = ""
    @State private var busy = false
    @State private var actionError: String?
    @State private var showScanner = false

    enum Step {
        case welcome
        case form
    }

    var body: some View {
        ZStack {
            JazTheme.bg.ignoresSafeArea()
            PixelField(calm: step == .form || busy)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()
                content
                    .padding(.horizontal, 28)
                    .frame(maxWidth: 430)
                Spacer()
                errorText
                    .padding(.horizontal, 32)
                    .padding(.bottom, 24)
            }
        }
        .sheet(isPresented: $showScanner) {
            ScannerSheet(
                onScan: { value in
                    showScanner = false
                    rawURL = value
                    Task { await submit() }
                },
                onCancel: { showScanner = false }
            )
        }
        .onAppear {
            if case let .failed(message) = connection.status {
                actionError = message
                step = .form
            }
        }
        .animation(.easeOut(duration: 0.18), value: actionError)
    }

    private var content: some View {
        VStack(spacing: 22) {
            VStack(spacing: 14) {
                JazWordmark(fontSize: 78)
                Text(step == .welcome ? "Welcome to Jaz" : "Pair with your Jaz server")
                    .font(JazFont.ui(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(step == .welcome ? "Connect this device to your remote backend." : "Scan the QR code your server prints, or paste the URL.")
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
            .padding(.bottom, 8)

            Group {
                switch step {
                case .welcome:
                    welcomeButtons
                case .form:
                    connectForm
                }
            }
            .animation(.spring(response: 0.36, dampingFraction: 0.88), value: step)
        }
    }

    private var welcomeButtons: some View {
        VStack(spacing: 10) {
            PrimaryButton(title: "Scan QR code", systemImage: "qrcode.viewfinder") {
                actionError = nil
                showScanner = true
            }
            SecondaryButton(title: "Paste server URL", systemImage: "link") {
                actionError = nil
                step = .form
            }
        }
    }

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            URLField(text: $rawURL, isBusy: busy)

            HStack(spacing: 8) {
                Button {
                    actionError = nil
                    showScanner = true
                } label: {
                    Label("Scan", systemImage: "qrcode.viewfinder")
                        .font(JazFont.ui(13, weight: .medium))
                        .foregroundStyle(JazTheme.ink2)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(JazTheme.surface2))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    Task { await submit() }
                } label: {
                    HStack(spacing: 8) {
                        if busy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(JazTheme.onPrimary)
                        }
                        Text(busy ? "Connecting" : "Connect")
                    }
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(busy || rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
            }

            Button {
                actionError = nil
                step = .welcome
            } label: {
                Text("Back")
                    .font(JazFont.ui(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .jazPanelBackground(cornerRadius: 16)
    }

    @ViewBuilder
    private var errorText: some View {
        if let actionError {
            Text(actionError)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.danger)
                .multilineTextAlignment(.center)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func submit() async {
        let value = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        busy = true
        actionError = nil
        defer { busy = false }
        if let error = await connection.connect(rawURL: value) {
            actionError = error
        }
    }
}

private struct URLField: View {
    @Binding var text: String
    var isBusy: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            TextField("http://127.0.0.1:1111?key=...", text: $text)
                .font(JazFont.mono(13))
                .foregroundStyle(JazTheme.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .disabled(isBusy)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(JazTheme.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear URL")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Capsule().fill(JazTheme.bg))
        .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
    }
}

private struct PrimaryButton: View {
    var title: String
    var systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.onPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(Capsule().fill(JazTheme.primary))
        }
        .buttonStyle(PressableButtonStyle())
    }
}

private struct SecondaryButton: View {
    var title: String
    var systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(Capsule().fill(JazTheme.surface))
                .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
        }
        .buttonStyle(PressableButtonStyle())
    }
}

private struct ScannerSheet: View {
    var onScan: (String) -> Void
    var onCancel: () -> Void

    @State private var error: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            QRScannerView(onScan: onScan, onError: { error = $0 })
                .ignoresSafeArea()

            VStack {
                HStack {
                    Spacer()
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .padding(.top, 12)
                    .padding(.trailing, 16)
                }
                Spacer()
                if let error {
                    Text(error)
                        .font(JazFont.ui(13, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(14)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 24)
                        .padding(.bottom, 28)
                } else {
                    Text("Scan the Jaz pairing QR code")
                        .font(JazFont.ui(13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.bottom, 32)
                }
            }
        }
    }
}
