import SwiftUI

extension View {
    /// Adds desktop's Save as artifact to a page that shows a widget or a
    /// document: one tap saves it to the person's Artifacts, and the saved
    /// app's card then stands at the foot of the page, opening it as the
    /// page's `openPublishedApp` does. Nil when there is nothing here to save.
    func savesAsApp(_ bundle: AppBundleInput?) -> some View {
        modifier(SaveAsApp(bundle: bundle))
    }
}

private struct SaveAsApp: ViewModifier {
    enum Phase: Equatable {
        case idle
        case saving
        case saved(PublishedApp)
        case failed(String)
    }

    var bundle: AppBundleInput?

    @Environment(AppLibraryStore.self) private var library: AppLibraryStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var phase = Phase.idle

    func body(content: Content) -> some View {
        content
            .toolbar {
                // Once saved, the app's card below is what the page offers.
                if let bundle, let library, library.canSaveApps, !isSaved {
                    ToolbarItem(placement: .topBarTrailing) {
                        button(bundle, in: library)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                outcome
            }
            // What was saved is no longer what the page shows.
            .onChange(of: bundle) { _, _ in
                phase = .idle
            }
    }

    private var isSaved: Bool {
        if case .saved = phase { return true }
        return false
    }

    @ViewBuilder
    private func button(_ bundle: AppBundleInput, in library: AppLibraryStore) -> some View {
        if phase == .saving {
            ProgressView()
                .accessibilityLabel("Saving as artifact")
        } else {
            Button("Save as artifact", systemImage: "plus.app") {
                save(bundle, in: library)
            }
            .labelStyle(.iconOnly)
        }
    }

    @ViewBuilder
    private var outcome: some View {
        switch phase {
        case let .saved(app):
            AppDeliverableCard(deliverable: AppDeliverable(app: app))
                .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        case let .failed(message):
            ErrorNotice(message: message, context: "Save as artifact")
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .transition(.opacity)
        case .idle, .saving:
            EmptyView()
        }
    }

    private func save(_ bundle: AppBundleInput, in library: AppLibraryStore) {
        // A second tap before the button gives way saves nothing more.
        guard phase != .saving else { return }
        phase = .saving
        Task {
            let next: Phase
            do {
                next = .saved(try await library.saveApp(bundle))
            } catch {
                next = .failed(error.localizedDescription)
            }
            // A page that moved on while the save ran shows nothing about it.
            guard phase == .saving else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.15)) {
                phase = next
            }
        }
    }
}
