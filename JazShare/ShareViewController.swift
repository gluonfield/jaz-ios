import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        guard let context = extensionContext else { return }
        let providers = context.inputItems.compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] }
            .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        let host = UIHostingController(rootView: SharePhotosView(providers: providers, context: context))
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }
}

private struct SharePhotosView: View {
    let providers: [NSItemProvider]
    let context: NSExtensionContext
    @State private var saving = false
    @State private var saved = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: saved ? "checkmark.circle" : "photo.on.rectangle")
                    .font(.largeTitle)
                    .accessibilityHidden(true)
                if saved {
                    Text("Saved to Jaz").font(.headline)
                    Text("Open Jaz to add the photos to a new chat. Nothing has been sent.")
                } else if providers.isEmpty || providers.count > SharedPhotoInbox.maximumPhotos {
                    Text("Select up to \(SharedPhotoInbox.maximumPhotos) images to share with Jaz.")
                } else {
                    Text("Save \(providers.count) \(providers.count == 1 ? "image" : "images") for your next chat.")
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                    Button {
                        saving = true
                        error = nil
                        Task {
                            do {
                                try await savePhotos()
                                saved = true
                            } catch {
                                self.error = error.localizedDescription
                            }
                            saving = false
                        }
                    } label: {
                        if saving {
                            ProgressView().accessibilityLabel("Saving images")
                        } else {
                            Text("Save to Jaz")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving)
                }
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .navigationTitle("Jaz")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if saved {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { context.completeRequest(returningItems: nil) }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { context.cancelRequest(withError: CancellationError()) }
                            .disabled(saving)
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func savePhotos() async throws {
        let root = try SharedPhotoInbox.root()
        let staging = try SharedPhotoInbox.begin(in: root)
        defer { try? FileManager.default.removeItem(at: staging) }
        var remainingBytes = SharedPhotoInbox.maximumBatchBytes
        for (index, provider) in providers.enumerated() {
            remainingBytes -= try await Self.copyPhoto(from: provider, index: index, to: staging, byteBudget: remainingBytes)
        }
        try SharedPhotoInbox.publish(staging, in: root)
    }

    private nonisolated static func copyPhoto(
        from provider: NSItemProvider, index: Int, to staging: URL, byteBudget: Int
    ) async throws -> Int {
        let type = provider.registeredTypeIdentifiers.lazy.compactMap { UTType($0) }
            .first { $0.conforms(to: .image) && $0 != .image } ?? .image
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                // The provider's temporary file is only available during this callback.
                do {
                    guard let url else { throw error ?? SharedPhotoInbox.Failure.unsupported }
                    let size = try SharedPhotoInbox.photoSize(url)
                    guard size <= byteBudget else { throw SharedPhotoInbox.Failure.tooLarge }
                    let destination = staging.appending(path: "\(index).image")
                    try FileManager.default.copyItem(at: url, to: destination)
                    try FileManager.default.setAttributes([
                        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                    ], ofItemAtPath: destination.path)
                    continuation.resume(returning: size)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
