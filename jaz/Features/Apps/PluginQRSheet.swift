import CoreImage.CIFilterBuiltins
import SwiftUI

struct PluginQRSheet: View {
    let start: PluginQR
    @Environment(ConnectionStore.self) private var connection
    @Environment(PluginStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var status: PluginQR?
    @State private var password = ""
    @State private var failure: String?
    @State private var submitting = false

    var body: some View {
        NavigationStack {
            Form {
                if let image = codeImage {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none).resizable().scaledToFit()
                        .padding().background(.white)
                }
                ForEach(start.instructions ?? [], id: \.self) { Text($0) }
                if status?.status == "password_required" {
                    SecureField("Password", text: $password)
                    Button("Sign in") { Task { await update(password: password) } }
                        .disabled(password.isEmpty || submitting)
                }
                if let message = failure ?? status?.error {
                    Text(message)
                } else if status?.status == "expired" || status?.status == "failed" {
                    Text("Close and reconnect for a new code.")
                }
            }
            .navigationTitle("Scan to connect")
            .toolbar { Button("Close") { dismiss() } }
        }
        .task { await update() }
        .onDisappear {
            guard let client = connection.repository?.client else { return }
            Task { _ = try? await client.exchange(path, method: "DELETE") }
        }
    }

    private var codeImage: CGImage? {
        guard let code = status?.code ?? start.code else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    private var path: String {
        RemoteSessionRepository.pathComponentPath(["v1", "plugins", "qr", start.id])
    }

    private func update(password: String? = nil) async {
        guard !submitting, let client = connection.repository?.client else { return }
        submitting = true
        failure = nil
        defer { submitting = false }
        do {
            if let password {
                status = try await client.post(path + "/password", body: ["password": password])
                self.password = ""
            }
            while status == nil || status?.status == "pending" || status?.status == "scanned" {
                try await Task.sleep(for: .seconds(2))
                status = try await client.get(path + "/status")
            }
            if status?.status == "connected" {
                await store.refresh()
                dismiss()
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}
