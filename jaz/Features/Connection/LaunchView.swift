import SwiftUI

struct LaunchView: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var step: Step = .welcome
    @State private var rawURL = ""
    @State private var label = ""
    @State private var token = ""
    @State private var busy = false
    @State private var actionError: String?
    @State private var showScanner = false
    @FocusState private var focusedField: Field?

    enum Step {
        case welcome
        case form
        case token
    }

    enum Field {
        case url
        case label
        case token
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                JazTheme.bg.ignoresSafeArea()
                ConnectionLandscape()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .opacity(step == .welcome && connection.savedEndpoints.isEmpty && geometry.size.height > 650 && !dynamicTypeSize.isAccessibilitySize ? 0.65 : 0)
                    .ignoresSafeArea(.container, edges: .bottom)

                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: 40)
                        content
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 28)
                            .frame(maxWidth: 430)
                        Spacer(minLength: step == .welcome && connection.savedEndpoints.isEmpty ? 260 : 40)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .sheet(isPresented: $showScanner) {
            ConnectionScannerSheet(
                onScan: { value in
                    showScanner = false
                    rawURL = value
                    token = ""
                    Task { await submit() }
                },
                onCancel: { showScanner = false }
            )
        }
        .onAppear {
            syncWithConnectionStatus()
        }
        .onChange(of: connection.status) { _, _ in
            syncWithConnectionStatus()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: step)
    }

    private var content: some View {
        VStack(spacing: 28) {
            ConnectionWordmark()
                .frame(width: 240)
                .padding(.bottom, 4)

            if step != .welcome {
                VStack(spacing: 10) {
                    Text(step == .token ? "Enter access token" : "Connect to Jaz")
                        .font(.title.weight(.semibold))
                        .tracking(-0.6)
                        .foregroundStyle(JazTheme.ink)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text(step == .token
                        ? BackendSettings.defaultLabel(for: rawURL)
                        : "Enter a Jaz Cloud or local server URL.")
                        .font(.subheadline)
                        .foregroundStyle(JazTheme.ink2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(3)
                }
            }

            VStack(spacing: 18) {
                switch step {
                case .welcome:
                    welcomeContent
                case .form:
                    connectForm
                case .token:
                    tokenForm
                }
                errorText
            }
        }
    }

    private var welcomeContent: some View {
        VStack(spacing: 14) {
            if !connection.savedEndpoints.isEmpty {
                VStack(spacing: 8) {
                    ForEach(connection.savedEndpoints) { endpoint in
                        savedEndpointRow(endpoint)
                    }
                }
                .padding(.bottom, 6)
            }

            Button {
                actionError = nil
                rawURL = ""
                label = ""
                token = ""
                step = .form
                focusedField = .url
            } label: {
                Label(
                    connection.savedEndpoints.isEmpty ? "Connect to a server" : "Connect to a different server",
                    systemImage: "link"
                )
            }
            .buttonStyle(ConnectionButtonStyle(primary: connection.savedEndpoints.isEmpty))
            .disabled(busy)

            Button {
                actionError = nil
                showScanner = true
            } label: {
                Label("Scan QR code", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(ConnectionButtonStyle())
            .disabled(busy)

            Text("Sign in with Jaz Cloud, or connect to a local server over Tailscale or LAN.")
                .font(.footnote)
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
                .padding(.top, 4)
        }
    }

    private func savedEndpointRow(_ endpoint: SavedEndpoint) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { await connectSaved(endpoint) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: endpoint.mode == .cloud ? "cloud" : "desktopcomputer")
                        .font(.body.weight(.medium))
                        .foregroundStyle(JazTheme.primary)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(endpoint.mode == .cloud ? (endpoint.orgName?.trimmed.nilIfEmpty ?? endpoint.label) : endpoint.label)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                        Text(endpoint.mode == .cloud ? (endpoint.userEmail?.trimmed.nilIfEmpty ?? endpointHost(endpoint.url)) : endpointHost(endpoint.url))
                            .font(.caption)
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if connection.hasToken(for: endpoint.url) {
                        Circle()
                            .fill(JazTheme.primary)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel("Signed in")
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(JazTheme.ink3)
                }
                .padding(.vertical, 14)
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)

            Menu {
                if connection.hasToken(for: endpoint.url) {
                    Button {
                        services.signOut(endpoint: endpoint)
                    } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
                Button(role: .destructive) {
                    services.removeEndpoint(endpoint)
                } label: {
                    Label("Remove server", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Options for \(endpoint.label)")
            .disabled(busy)
        }
        .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(JazTheme.borderDim, lineWidth: 1)
        }
    }

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Server URL")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(JazTheme.ink2)
                .padding(.leading, 3)

            HStack(spacing: 8) {
                TextField("https://jaz.example.com", text: $rawURL)
                    .font(.body)
                    .foregroundStyle(JazTheme.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .url)
                    .disabled(busy)
                    .accessibilityLabel("Server URL")
                    .onSubmit {
                        Task { await submit() }
                    }

                if !rawURL.isEmpty {
                    Button {
                        rawURL = ""
                        focusedField = .url
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(JazTheme.ink3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityLabel("Clear server URL")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, rawURL.isEmpty ? 16 : 4)
            .frame(minHeight: 56)
            .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(focusedField == .url ? JazTheme.primary.opacity(0.65) : JazTheme.borderDim, lineWidth: 1)
            }

            TextField("Label (optional, e.g. Staging Cloud)", text: $label)
                .font(.body)
                .foregroundStyle(JazTheme.ink)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focusedField, equals: .label)
                .disabled(busy)
                .accessibilityLabel("Server label")
                .onSubmit {
                    Task { await submit() }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(focusedField == .label ? JazTheme.primary.opacity(0.65) : JazTheme.borderDim, lineWidth: 1)
                }

            Button {
                Task { await submit() }
            } label: {
                HStack(spacing: 10) {
                    Text(busy ? "Connecting…" : "Continue")
                        .liveShimmer(active: busy, color: JazTheme.onPrimary)
                    if !busy {
                        Image(systemName: "arrow.right")
                    }
                }
            }
            .buttonStyle(ConnectionButtonStyle(primary: true))
            .disabled(busy || rawURL.trimmed.isEmpty)
            .opacity(rawURL.trimmed.isEmpty ? 0.5 : 1)

            HStack {
                Button {
                    actionError = nil
                    focusedField = nil
                    step = .welcome
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        .frame(minHeight: 44)
                }
                Spacer()
                Button {
                    actionError = nil
                    focusedField = nil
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

    private var tokenForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Access token")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(JazTheme.ink2)
                .padding(.leading, 3)

            SecureField("Paste local server token", text: $token)
                .font(.body)
                .foregroundStyle(JazTheme.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focusedField, equals: .token)
                .disabled(busy)
                .accessibilityLabel("Access token")
                .onSubmit {
                    Task { await submitToken() }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 56)
                .background(JazTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(focusedField == .token ? JazTheme.primary.opacity(0.65) : JazTheme.borderDim, lineWidth: 1)
                }

            Button {
                Task { await submitToken() }
            } label: {
                HStack(spacing: 10) {
                    Text(busy ? "Connecting…" : "Connect")
                        .liveShimmer(active: busy, color: JazTheme.onPrimary)
                    if !busy {
                        Image(systemName: "arrow.right")
                    }
                }
            }
            .buttonStyle(ConnectionButtonStyle(primary: true))
            .disabled(busy || token.trimmed.isEmpty)
            .opacity(token.trimmed.isEmpty ? 0.5 : 1)

            HStack {
                Button {
                    actionError = nil
                    token = ""
                    focusedField = nil
                    step = .form
                } label: {
                    Label("Change server", systemImage: "chevron.left")
                        .frame(minHeight: 44)
                }
                Spacer()
                Button {
                    actionError = nil
                    focusedField = nil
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

    private func syncWithConnectionStatus() {
        switch connection.status {
        case let .needsToken(baseURL):
            rawURL = baseURL
            actionError = nil
            step = .token
            focusedField = .token
        case let .failed(message):
            actionError = message
            if !connection.baseURL.isEmpty {
                rawURL = connection.baseURL
            }
            if step == .welcome {
                step = .form
            }
        case .disconnected:
            if !connection.baseURL.isEmpty && rawURL.isEmpty {
                rawURL = connection.baseURL
            }
        case .checking, .connected:
            break
        }
    }

    private func connectSaved(_ endpoint: SavedEndpoint) async {
        guard !busy else { return }
        busy = true
        actionError = nil
        rawURL = endpoint.url
        label = endpoint.label
        defer { busy = false }
        if let error = await services.connect(rawURL: endpoint.url, label: endpoint.label) {
            actionError = error
        }
    }

    private func submit() async {
        let value = rawURL.trimmed
        guard !value.isEmpty, !busy else { return }
        focusedField = nil
        busy = true
        actionError = nil
        defer { busy = false }
        let customLabel = label.trimmed
        if let error = await services.connect(
            rawURL: value,
            label: customLabel.isEmpty ? nil : customLabel
        ) {
            actionError = error
        }
    }

    private func submitToken() async {
        let value = rawURL.trimmed
        let secret = token.trimmed
        guard !value.isEmpty, !secret.isEmpty, !busy else { return }
        focusedField = nil
        busy = true
        actionError = nil
        defer { busy = false }
        let customLabel = label.trimmed
        if let error = await services.connect(
            rawURL: value,
            bearerToken: secret,
            label: customLabel.isEmpty ? nil : customLabel
        ) {
            actionError = error
        }
    }

    private func endpointHost(_ url: String) -> String {
        URLComponents(string: url)?.host ?? url
    }
}

struct ConnectionScannerSheet: View {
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
                    Text("Scan a Jaz server QR code")
                        .font(JazFont.ui(13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.bottom, 32)
                }
            }
        }
    }
}
