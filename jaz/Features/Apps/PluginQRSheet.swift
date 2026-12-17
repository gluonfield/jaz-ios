import CoreImage.CIFilterBuiltins
import SwiftUI

struct PluginQRSheet: View {
    let session: PluginQRSession
    @Environment(PluginStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var status: PluginQR?
    @State private var password = ""
    @State private var failure: String?
    @State private var submission: Task<Void, Never>?

    private var phase: String { status?.status ?? session.start.status }

    var body: some View {
        NavigationStack {
            Form {
                if let image = codeImage {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none).resizable().scaledToFit()
                        .padding().background(.white)
                }
                ForEach(session.start.instructions ?? [], id: \.self) { Text($0) }
                if phase == "password_required" {
                    SecureField("Password", text: $password)
                    Button("Sign in") {
                        submission = Task {
                            await update(password: password)
                            submission = nil
                        }
                    }
                    .disabled(password.isEmpty || submission != nil)
                }
                if let message = failure ?? status?.error {
                    Text(message)
                } else if phase == "expired" || phase == "failed" {
                    Text("Close and reconnect for a new code.")
                }
            }
            .navigationTitle("Scan to connect")
            .toolbar { Button("Close") { dismiss() } }
        }
        .task { await update() }
        .onDisappear {
            submission?.cancel()
            Task { await session.close() }
        }
    }

    private var codeImage: CGImage? {
        guard let code = status?.code ?? session.start.code else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    private func update(password: String? = nil) async {
        failure = nil
        do {
            if let password {
                status = try await session.submit(password)
                self.password = ""
            }
            while ["pending", "scanned"].contains(phase) {
                try await Task.sleep(for: .seconds(2))
                status = try await session.poll()
            }
            try Task.checkCancellation()
            if phase == "connected" {
                await store.refresh()
                dismiss()
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}
