import SwiftUI

struct SpeechModelProgress: View {
    let store: TinyASRModelStore

    var body: some View {
        let percent = store.downloadProgress.formatted(.percent.precision(.fractionLength(0)))
        VStack(spacing: 4) {
            HStack {
                Text(store.downloadState.label)
                Spacer(minLength: 4)
                Text(percent).monospacedDigit().fixedSize()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            ProgressView(value: store.downloadProgress)
                .progressViewStyle(.linear)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.downloadState.label)
        .accessibilityValue(percent)
    }
}

struct TranscriptionSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = TinyASRModelStore.shared
    @State private var search = ""

    private var filteredPacks: [TinyASRPack] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return TinyASRCatalog.packs }
        return TinyASRCatalog.packs.filter { pack in
            pack.label.lowercased().contains(query)
                || pack.id.lowercased().contains(query)
                || pack.languages.contains { TinyASRCatalog.languageName($0).lowercased().contains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    let activePack = store.selectedPack
                    Picker("Language", selection: Binding(
                        get: { store.selectedLang },
                        set: { lang in
                            do {
                                try store.selectPack(activePack.id, lang: lang)
                            } catch {
                                store.error = error.localizedDescription
                            }
                        }
                    )) {
                        ForEach(activePack.languages, id: \.self) { code in
                            Text(TinyASRCatalog.languageName(code)).tag(code)
                        }
                    }
                    .disabled(!store.installedPackIDs.contains(activePack.id))
                } header: {
                    Text("Active pack · \(store.selectedPack.label)")
                } footer: {
                    Text("Runs on device with Telegram TinyASR (Apache-2.0) and Silero VAD (MIT). Models unload when idle (0 MB RAM).")
                }

                if let error = store.error {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    ForEach(filteredPacks) { pack in
                        let installed = store.installedPackIDs.contains(pack.id)
                        let selected = store.selectedPackID == pack.id
                        let downloading = store.downloadingPackID == pack.id
                        let busy = store.downloadingPackID != nil
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(pack.label)
                                        .font(.subheadline.weight(.medium))
                                    if pack.id == TinyASRCatalog.defaultPackID {
                                        Text("Default")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text("\(pack.sizeText) · \(pack.languages.map(TinyASRCatalog.languageName).joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if downloading {
                                    SpeechModelProgress(store: store)
                                }
                            }
                            Spacer()
                            if downloading {
                                Button(action: store.cancelDownload) {
                                    Image(systemName: "xmark.circle")
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Cancel download")
                            } else if installed {
                                if selected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.primary)
                                } else {
                                    Button("Use") {
                                        try? store.selectPack(pack.id)
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Button(role: .destructive) {
                                    try? store.removePack(pack.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .disabled(busy)
                            } else {
                                Button("Download") {
                                    Task {
                                        try? await store.downloadPack(pack.id)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(busy)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Language packs")
                } footer: {
                    Text("Packs are downloaded on demand and verified with SHA-256 before installation.")
                }
            }
            .searchable(text: $search, prompt: "Filter languages")
            .navigationTitle("Transcription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { store.refreshInstalled() }
        }
    }
}
