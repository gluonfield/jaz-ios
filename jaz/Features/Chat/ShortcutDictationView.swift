import SwiftUI

struct ShortcutDictationView: View {
    let destination: ShortcutBotDestination

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ConnectionStore.self) private var connection
    @Environment(ToastStore.self) private var toasts
    @State private var dictation = ComposerDictation()
    @State private var started = false
    @State private var text = ""
    @State private var sending = false
    @State private var sendError: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Message to \(destination.name)", text: $text, axis: .vertical)
                    .lineLimit(3...8)
                    .disabled(dictation.phase != nil || sending)
                if dictation.phase != nil {
                    ComposerDictationControls(dictation: dictation)
                } else {
                    Button("Record", systemImage: "mic", action: record)
                        .disabled(sending)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle(destination.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send", action: send)
                        .disabled(sending || dictation.phase != nil || text.trimmed.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(sending)
        .task(id: scenePhase) {
            guard scenePhase == .active, !started else { return }
            started = true
            record()
        }
        .onDisappear { dictation.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                dictation.finish()
            }
        }
        .alert("Could not dictate", isPresented: Binding(
            get: { dictation.error != nil },
            set: { if !$0 { dictation.error = nil } }
        )) {
            Button("OK", role: .cancel) { dictation.error = nil }
        } message: {
            Text(dictation.error ?? "")
        }
        .alert("Could not send", isPresented: Binding(
            get: { sendError != nil },
            set: { if !$0 { sendError = nil } }
        )) {
            Button("OK", role: .cancel) { sendError = nil }
        } message: {
            Text(sendError ?? "")
        }
    }

    private func record() {
        dictation.start { transcript in
            text = ComposerDictation.inserting(transcript, into: text)
        }
    }

    private func send() {
        guard !sending else { return }
        sending = true
        let message = text
        Task {
            defer { sending = false }
            do {
                try await connection.sendShortcutMessage(message, to: destination)
                dismiss()
                toasts.show("Sent to \(destination.name).", style: .success)
            } catch {
                sendError = error.localizedDescription
            }
        }
    }
}
