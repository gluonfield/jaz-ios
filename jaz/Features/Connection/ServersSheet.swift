import SwiftUI

struct ServersSheet: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.dismiss) private var dismiss

    @State private var newURL = ""
    @State private var newLabel = ""
    @State private var newToken = ""
    @State private var showScanner = false
    @State private var renaming: SavedEndpoint?
    @State private var renameText = ""
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            Form {
                if !connection.savedEndpoints.isEmpty {
                    Section("Saved Servers") {
                        ForEach(connection.savedEndpoints) { endpoint in
                            endpointRow(endpoint)
                        }
                    }
                }

                Section {
                    TextField("Server URL (https://...)", text: $newURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Label (optional, e.g. Staging Cloud)", text: $newLabel)
                        .autocorrectionDisabled()
                    SecureField("Access token (optional, local servers)", text: $newToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect") {
                        connectNew()
                    }
                    .disabled(newURL.trimmed.isEmpty)
                    Button {
                        showScanner = true
                    } label: {
                        Label("Scan QR code", systemImage: "qrcode.viewfinder")
                    }
                } header: {
                    Text("Add Server")
                } footer: {
                    Text("Jaz Cloud servers sign in through your browser. Local servers use a bearer token or QR code.")
                }

                if let actionError {
                    Section {
                        Text(actionError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if let current = connection.activeEndpoint {
                    Section {
                        Button("Sign out of \(current.label)", role: .destructive) {
                            dismiss()
                            services.signOut()
                        }
                    }
                }
            }
            .navigationTitle("Servers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showScanner) {
                ConnectionScannerSheet(
                    onScan: { scanned in
                        showScanner = false
                        connectScanned(scanned)
                    },
                    onCancel: { showScanner = false }
                )
            }
            .alert(
                "Rename Server",
                isPresented: Binding(
                    get: { renaming != nil },
                    set: { if !$0 { renaming = nil } }
                )
            ) {
                TextField("Label", text: $renameText)
                Button("Save") {
                    if let endpoint = renaming {
                        connection.renameEndpoint(url: endpoint.url, label: renameText)
                    }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) {
                    renaming = nil
                }
            }
        }
    }

    private func endpointRow(_ endpoint: SavedEndpoint) -> some View {
        let isActive = endpoint.url == connection.baseURL
        return Button {
            guard !isActive else {
                dismiss()
                return
            }
            switchTo(endpoint)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: endpoint.mode == .cloud ? "cloud" : "desktopcomputer")
                    .foregroundStyle(isActive ? JazTheme.primary : .secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(endpoint.label)
                        .foregroundStyle(.primary)
                        .fontWeight(isActive ? .semibold : .regular)
                    Text(endpointSubtitle(endpoint))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(JazTheme.primary)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                if isActive {
                    dismiss()
                }
                services.removeEndpoint(endpoint)
            } label: {
                Label("Remove", systemImage: "trash")
            }

            if connection.hasToken(for: endpoint.url) {
                Button {
                    if isActive {
                        dismiss()
                    }
                    services.signOut(endpoint: endpoint)
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .tint(.orange)
            }
        }
        .contextMenu {
            Button {
                renameText = endpoint.label
                renaming = endpoint
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            if connection.hasToken(for: endpoint.url) {
                Button {
                    if isActive {
                        dismiss()
                    }
                    services.signOut(endpoint: endpoint)
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
            Button(role: .destructive) {
                if isActive {
                    dismiss()
                }
                services.removeEndpoint(endpoint)
            } label: {
                Label("Remove server", systemImage: "trash")
            }
        }
    }

    private func endpointSubtitle(_ endpoint: SavedEndpoint) -> String {
        let host = URLComponents(string: endpoint.url)?.host ?? endpoint.url
        let modeText = endpoint.mode == .cloud ? "Cloud" : "Local"
        let signedOut = connection.hasToken(for: endpoint.url) ? "" : " · Signed out"
        return "\(modeText) · \(host)\(signedOut)"
    }

    private func switchTo(_ endpoint: SavedEndpoint) {
        dismiss()
        Task {
            _ = await services.connect(rawURL: endpoint.url, label: endpoint.label)
        }
    }

    private func connectNew() {
        let raw = newURL.trimmed
        let parsed = BackendSettings.parseConnectURL(raw)
        let target = BackendSettings.normalizeBaseURL(parsed.url)
        guard !target.isEmpty else {
            actionError = "Enter a server URL"
            return
        }
        guard BackendSettings.isSecureConnection(target) else {
            actionError = "Remote connections require HTTPS"
            return
        }
        actionError = nil
        let label = newLabel.trimmed.isEmpty ? nil : newLabel.trimmed
        let token = newToken.trimmed.isEmpty ? nil : newToken.trimmed
        dismiss()
        Task {
            _ = await services.connect(rawURL: raw, bearerToken: token, label: label)
        }
    }

    private func connectScanned(_ scanned: String) {
        let parsed = BackendSettings.parseConnectURL(scanned)
        let target = BackendSettings.normalizeBaseURL(parsed.url)
        guard !target.isEmpty else {
            actionError = "QR code did not contain a valid server URL"
            return
        }
        guard BackendSettings.isSecureConnection(target) else {
            actionError = "Remote connections require HTTPS"
            return
        }
        actionError = nil
        dismiss()
        Task {
            _ = await services.connect(rawURL: scanned)
        }
    }
}
