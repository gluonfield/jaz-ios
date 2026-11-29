import SwiftUI

struct ServersSheet: View {
    @Environment(AppServices.self) private var services
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.dismiss) private var dismiss

    @State private var newURL = ""
    @State private var newToken = ""
    @State private var showScanner = false
    @State private var renaming: SavedEndpoint?
    @State private var renameText = ""
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            Form {
                if !connection.cloudEndpoints.isEmpty {
                    Section("Cloud Workspaces") {
                        ForEach(connection.cloudEndpoints) { endpoint in
                            cloudWorkspaceRow(endpoint)
                        }
                        if connection.isCloud, connection.activeEndpoint != nil {
                            Button("Sign out of \(connection.workspaceDisplayName)", role: .destructive) {
                                dismiss()
                                services.signOut()
                            }
                        }
                    }
                }

                if !connection.localEndpoints.isEmpty {
                    Section("Local Servers") {
                        ForEach(connection.localEndpoints) { endpoint in
                            localEndpointRow(endpoint)
                        }
                    }
                }

                Section {
                    TextField("Server URL (https://...)", text: $newURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Access token (local servers only)", text: $newToken)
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
                    Text(connection.savedEndpoints.isEmpty ? "Connect" : "Change Server")
                } footer: {
                    Text("Saved Cloud workspaces use browser sign-in. Local Mac servers use a bearer token or QR code.")
                }

                if let actionError {
                    Section {
                        Text(actionError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !connection.isCloud, let current = connection.activeEndpoint {
                    Section {
                        Button("Sign out of \(current.label)", role: .destructive) {
                            dismiss()
                            services.signOut()
                        }
                    }
                }
            }
            .navigationTitle(connection.isCloud ? "Workspace" : "Server")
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

    private func cloudWorkspaceRow(_ endpoint: SavedEndpoint) -> some View {
        let isActive = endpoint.url == connection.baseURL
        let title = isActive
            ? connection.workspaceDisplayName
            : (endpoint.orgName?.trimmed.nilIfEmpty ?? endpoint.label)
        let email = (isActive ? connection.cloudProfile?.email?.trimmed.nilIfEmpty : nil)
            ?? endpoint.userEmail?.trimmed.nilIfEmpty
        let role = isActive ? connection.cloudProfile?.role?.trimmed.nilIfEmpty : nil
        let host = URLComponents(string: endpoint.url)?.host ?? endpoint.url

        return Button {
            guard !isActive else {
                dismiss()
                return
            }
            switchTo(endpoint)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isActive ? "cloud.fill" : "cloud")
                    .foregroundStyle(isActive ? JazTheme.primary : .secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .foregroundStyle(.primary)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        if let role {
                            Text(role.capitalized)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(JazTheme.ink2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(JazTheme.surface2))
                        }
                    }
                    if let email {
                        Text(email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(host + (connection.hasToken(for: endpoint.url) ? "" : " · Signed out"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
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
            endpointSwipeActions(endpoint, isActive: isActive)
        }
        .contextMenu {
            endpointContextMenu(endpoint, isActive: isActive)
        }
    }

    private func localEndpointRow(_ endpoint: SavedEndpoint) -> some View {
        let isActive = endpoint.url == connection.baseURL
        let host = URLComponents(string: endpoint.url)?.host ?? endpoint.url
        let signedOut = connection.hasToken(for: endpoint.url) ? "" : " · Signed out"
        return Button {
            guard !isActive else {
                dismiss()
                return
            }
            switchTo(endpoint)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(isActive ? JazTheme.primary : .secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(endpoint.label)
                        .foregroundStyle(.primary)
                        .fontWeight(isActive ? .semibold : .regular)
                    Text("Local · \(host)\(signedOut)")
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
            endpointSwipeActions(endpoint, isActive: isActive)
        }
        .contextMenu {
            endpointContextMenu(endpoint, isActive: isActive)
        }
    }

    @ViewBuilder
    private func endpointSwipeActions(_ endpoint: SavedEndpoint, isActive: Bool) -> some View {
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

    @ViewBuilder
    private func endpointContextMenu(_ endpoint: SavedEndpoint, isActive: Bool) -> some View {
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
            Label("Remove", systemImage: "trash")
        }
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
        let token = newToken.trimmed.isEmpty ? nil : newToken.trimmed
        dismiss()
        Task {
            _ = await services.connect(rawURL: raw, bearerToken: token)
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
