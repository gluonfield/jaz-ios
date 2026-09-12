import SwiftUI

struct QueuedPromptEditor: View {
    let prompt: QueuedMessage
    var onSave: (String) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(prompt: QueuedMessage, onSave: @escaping (String) async -> String?) {
        self.prompt = prompt
        self.onSave = onSave
        _draft = State(initialValue: prompt.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Message", text: $draft, axis: .vertical)
                        .font(.body)
                        .lineLimit(5...12)
                        .focused($focused)
                        .disabled(saving)
                        .accessibilityLabel("Queued message")
                }
                if let error {
                    Section {
                        Text(error)
                            .foregroundStyle(JazTheme.danger)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(JazTheme.bg)
            .navigationTitle("Edit queued message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let submittedText = draft.trimmed
                        saving = true
                        error = nil
                        Task {
                            error = await onSave(submittedText)
                            saving = false
                            if error == nil {
                                dismiss()
                            }
                        }
                    } label: {
                        Text("Save")
                            .liveShimmer(active: saving, color: JazTheme.primary)
                    }
                    .disabled(saving || draft.trimmed.isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            focused = true
        }
    }
}
