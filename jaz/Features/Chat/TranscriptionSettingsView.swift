import SwiftUI

struct LanguageDownloadProgress: View {
    let store: TinyASRModelStore

    var body: some View {
        let percent = store.downloadProgress.formatted(.percent.precision(.fractionLength(0)))
        VStack(spacing: 4) {
            HStack {
                Text(store.downloadState.label)
                Spacer(minLength: 4)
                Text(percent).monospacedDigit().fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ProgressView(value: store.downloadProgress).progressViewStyle(.linear)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.downloadState.label)
        .accessibilityValue(percent)
    }
}

struct TranscriptionSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    private let store = TinyASRModelStore.shared
    @State private var search = ""
    @State private var failure: String?
    @State private var removal: [TinyASRPack] = []

    var body: some View {
        let query = search.trimmed
        let matches = store.languages.filter { $0.matches(query) }
        let downloaded = matches.filter { store.installedPackIDs.contains($0.pack.id) }
        let available = matches.filter { !store.installedPackIDs.contains($0.pack.id) && $0.id != store.downloading?.id }
        NavigationStack {
            List {
                if !downloaded.isEmpty {
                    Section("Downloaded") {
                        ForEach(downloaded) { language in
                            languageRow(language, installed: true)
                        }
                    }
                }
                if !available.isEmpty {
                    Section("Available") {
                        ForEach(available) { language in
                            languageRow(language, installed: false)
                        }
                    }
                }
            }
            .overlay {
                if matches.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .safeAreaInset(edge: .bottom) {
                if let language = store.downloading {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(language.name)
                            LanguageDownloadProgress(store: store)
                        }
                        Button(action: store.cancelDownload) {
                            Image(systemName: "xmark.circle").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Cancel download")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
            }
            .searchable(text: $search, prompt: "Search languages")
            .navigationTitle("Transcription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { store.refreshInstalled() }
            .confirmationDialog("Remove download?", isPresented: Binding(
                get: { !removal.isEmpty }, set: { if !$0 { removal = [] } }
            ), titleVisibility: .visible) {
                ForEach(removal) { pack in
                    Button(pack.languageList, role: .destructive) {
                        do { try store.removePack(pack.id) }
                        catch { failure = "Couldn’t remove the download. Try again." }
                    }
                }
            }
            .alert(failure ?? "", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func languageRow(_ language: TranscriptionLanguage, installed: Bool) -> some View {
        let selected = language.id == store.selectedLang && language.pack.id == store.selectedPackID
        let options = TinyASRCatalog.packsByLanguage[language.id] ?? []
        return Button {
            choose(language)
        } label: {
            HStack(spacing: 12) {
                Text(language.name).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !installed {
                    Text(language.pack.sizeText).font(.footnote).foregroundStyle(.secondary)
                    Image(systemName: "arrow.down.circle")
                } else if selected {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(installed ? language.name : "Download \(language.name)")
        .accessibilityValue(installed ? "" : language.pack.sizeText)
        .accessibilityAddTraits(installed && selected ? .isSelected : [])
        .disabled(!installed && store.downloading != nil)
        .swipeActions(allowsFullSwipe: false) {
            if installed && store.downloading == nil {
                Button("Remove", systemImage: "trash", role: .destructive) {
                    removal = options.filter { store.installedPackIDs.contains($0.id) }
                }
            }
        }
        .contextMenu {
            if options.count > 1 {
                ForEach(options) { pack in
                    let local = store.installedPackIDs.contains(pack.id)
                    Button(pack.languageList, systemImage: local ? "globe" : "arrow.down.circle") {
                        choose(TranscriptionLanguage(id: language.id, pack: pack))
                    }
                    .disabled(!local && store.downloading != nil)
                }
            }
        }
    }

    private func choose(_ language: TranscriptionLanguage) {
        Task {
            do {
                if store.installedPackIDs.contains(language.pack.id) {
                    try store.selectPack(language.pack.id, lang: language.id)
                } else {
                    try await store.download(language)
                }
            } catch is CancellationError {
                return
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
