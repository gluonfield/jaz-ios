import SwiftUI

/// Names a new board. A Cloud workspace can share it with the team; a local
/// server has one person, so its boards are their own.
struct CreateBoardSheet: View {
    @Environment(\.dismiss) private var dismiss

    var offersTeam = true
    let onCreate: (String, String) async throws -> Void

    @State private var name = ""
    @State private var visibility = "private"
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Board") {
                    TextField("Name (e.g. Ops Dashboard)", text: $name)
                        .autocorrectionDisabled()
                    if offersTeam {
                        Picker("Visibility", selection: $visibility) {
                            Text("Personal").tag("private")
                            Text("Team").tag("team")
                        }
                    }
                }

                if let error {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Creating…" : "Create") {
                        Task { await create() }
                    }
                    .disabled(saving || name.trimmed.isEmpty)
                }
            }
        }
    }

    private func create() async {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await onCreate(trimmed, visibility)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
