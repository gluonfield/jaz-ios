import SwiftUI

/// Dictation to a bot outside the open workspace, whose chat cannot open
/// here: the same recording bar, over the bot's draft.
struct ShortcutDictationView: View {
    let destination: ShortcutBotDestination

    @Environment(\.dismiss) private var dismiss
    @Environment(ConnectionStore.self) private var connection
    @Environment(AppPreferences.self) private var preferences
    @Environment(BotDictationStore.self) private var dictation
    @Environment(ToastStore.self) private var toasts
    @State private var text = ""
    @State private var sending = false
    @State private var sendError: String?

    private var recording: Bool {
        dictation.recording?.destination.id == destination.id
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Message to \(destination.name)", text: $text, axis: .vertical)
                    .lineLimit(3...8)
                    .disabled(recording || sending)
                Spacer(minLength: 0)
                if recording {
                    ComposerDictationControls(
                        dictation: dictation.recorder,
                        sending: dictation.recording?.sending == true,
                        onCancel: dictation.cancel,
                        onFinish: dictation.stop,
                        onSend: { dictation.send() }
                    )
                    .jazInputSurface()
                    .onDisappear(perform: dictation.stop)
                } else {
                    Button("Record", systemImage: "mic", action: record)
                        .disabled(sending || dictation.recording != nil)
                }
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
                        .disabled(sending || recording || text.trimmed.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(sending)
        .onAppear(perform: restoreDraft)
        .onChange(of: recording) { _, recording in
            if !recording {
                // A stopped recording leaves its words in the draft.
                restoreDraft()
            }
        }
        .onChange(of: text) { _, text in
            preferences.setDraft(text, for: destination.botID)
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

    private func restoreDraft() {
        text = preferences.draft(for: destination.botID)
    }

    private func record() {
        Task {
            do {
                try await dictation.start(destination)
            } catch is CancellationError {
                // Stopped before the microphone opened.
            } catch {
                dictation.error = error.localizedDescription
            }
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
                text = ""
                dismiss()
                toasts.show("Sent to \(destination.name).", style: .success)
            } catch {
                sendError = error.localizedDescription
            }
        }
    }
}
