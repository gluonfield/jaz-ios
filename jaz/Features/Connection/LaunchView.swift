import SwiftUI

struct LaunchView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var step: Step = .welcome
    @State private var rawURL = ""
    @State private var busy = false
    @State private var actionError: String?
    @State private var showScanner = false
    @FocusState private var urlFocused: Bool

    enum Step {
        case welcome
        case form
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                JazTheme.bg.ignoresSafeArea()
                ConnectionLandscape()
                    .opacity(step == .welcome && geometry.size.height > 650 && !dynamicTypeSize.isAccessibilitySize ? 0.65 : 0)
                    .ignoresSafeArea(.container, edges: .bottom)

                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: 40)
                        content
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 28)
                            .frame(maxWidth: 430)
                        Spacer(minLength: step == .welcome ? 260 : 40)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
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
                rawURL = connection.baseURL
                step = .form
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: step)
    }

    private var content: some View {
        VStack(spacing: 30) {
            ConnectionWordmark()
                .frame(width: 250)
                .padding(.bottom, 8)

            VStack(spacing: 12) {
                Text(step == .welcome ? "Bring Jaz with you." : "Connect to Jaz")
                    .font(.title.weight(.semibold))
                    .tracking(-0.6)
                    .foregroundStyle(JazTheme.ink)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(step == .welcome
                     ? "Your conversations, agents and ideas.\nRight where you left them."
                     : "Paste the connection link from Jaz\non your computer.")
                    .font(.subheadline)
                    .foregroundStyle(JazTheme.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
            }

            VStack(spacing: 18) {
                if step == .welcome {
                    welcomeButtons
                } else {
                    connectForm
                }
                errorText
            }
        }
    }

    private var welcomeButtons: some View {
        VStack(spacing: 12) {
            Button {
                actionError = nil
                showScanner = true
            } label: {
                Label("Scan QR code", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(ConnectionButtonStyle(primary: true))

            Button {
                actionError = nil
                step = .form
                urlFocused = true
            } label: {
                Label("Use a connection link", systemImage: "link")
            }
            .buttonStyle(ConnectionButtonStyle())

            Text("Find your QR code in Jaz under\nSettings → Devices.")
                .font(.footnote)
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
                .padding(.top, 8)
        }
    }

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connection link")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(JazTheme.ink2)
                .padding(.leading, 3)

            HStack(spacing: 8) {
                TextField("https://your-jaz-server", text: $rawURL)
                    .font(.body)
                    .foregroundStyle(JazTheme.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($urlFocused)
                    .disabled(busy)
                    .accessibilityLabel("Connection link")
                    .onSubmit {
                        Task { await submit() }
                    }

                if !rawURL.isEmpty {
                    Button {
                        rawURL = ""
                        urlFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(JazTheme.ink3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityLabel("Clear connection link")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, rawURL.isEmpty ? 16 : 4)
            .frame(minHeight: 58)
            .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(urlFocused ? JazTheme.primary.opacity(0.65) : JazTheme.borderDim, lineWidth: 1)
            }

            Button {
                Task { await submit() }
            } label: {
                HStack(spacing: 10) {
                    if busy {
                        ProgressView()
                            .tint(JazTheme.onPrimary)
                    }
                    Text(busy ? "Connecting…" : "Connect")
                    if !busy {
                        Image(systemName: "arrow.right")
                    }
                }
            }
            .buttonStyle(ConnectionButtonStyle(primary: true))
            .disabled(busy || rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)

            HStack {
                Button {
                    actionError = nil
                    urlFocused = false
                    step = .welcome
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        .frame(minHeight: 44)
                }
                Spacer()
                Button {
                    actionError = nil
                    urlFocused = false
                    showScanner = true
                } label: {
                    Label("Scan QR code", systemImage: "qrcode.viewfinder")
                        .frame(minHeight: 44)
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(JazTheme.ink2)
            .buttonStyle(.plain)
            .disabled(busy)
        }
    }

    @ViewBuilder
    private var errorText: some View {
        if let actionError {
            Label {
                Text(actionError)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle")
            }
            .font(.footnote)
            .foregroundStyle(JazTheme.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(JazTheme.dangerSoft, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func submit() async {
        let value = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !busy else {
            return
        }
        urlFocused = false
        busy = true
        actionError = nil
        defer {
            busy = false
        }
        if let error = await connection.connect(rawURL: value) {
            actionError = error
        }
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
                            .font(.jazSystem(16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Close scanner")
                    .padding(.top, 12)
                    .padding(.trailing, 16)
                }
                Spacer()
                if let error {
                    Text(error)
                        .font(.subheadline.weight(.medium))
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
