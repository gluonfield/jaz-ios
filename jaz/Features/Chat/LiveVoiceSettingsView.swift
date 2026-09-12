import SwiftUI

struct LiveVoiceSettingsView: View {
    var voice: LiveVoiceSession
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Speaker", isOn: Binding(
                        get: { !voice.speakerMuted },
                        set: { enabled in
                            if enabled == voice.speakerMuted {
                                voice.toggleSpeaker()
                            }
                        }
                    ))
                    .tint(JazTheme.primary)
                    .disabled(voice.phase != .listening)
                }

                if let settings = voice.settings {
                    Section {
                        Picker("Connection", selection: Binding(
                            get: { settings.provider },
                            set: { provider in
                                save(provider: provider, voiceName: "")
                            }
                        )) {
                            ForEach(settings.providers) { provider in
                                Text(provider.label)
                                    .tag(provider.id)
                                    .disabled(!provider.available)
                            }
                        }
                        .disabled(saving)

                        if let selected = settings.providers.first(where: { $0.id == settings.provider }),
                           !selected.available,
                           let reason = selected.reason {
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Voice connection")
                    } footer: {
                        Text("Uses the sign-in or API connection configured on your Jaz backend.")
                    }

                    Section {
                        ForEach(settings.voices, id: \.self) { name in
                            Button {
                                save(provider: settings.provider, voiceName: name)
                            } label: {
                                HStack {
                                    Text(name.capitalized)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if settings.voice == name {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                    }
                                }
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                            }
                            .disabled(saving)
                            .accessibilityValue(settings.voice == name ? "Selected" : "")
                        }
                    } header: {
                        Text("Speaking voice")
                    } footer: {
                        Text("Changes apply to your next voice conversation.")
                    }
                } else {
                    Section {
                        if voice.error.isEmpty {
                            Text("Loading voices…")
                                .liveShimmer()
                        } else {
                            Button("Try loading voices again") {
                                Task { await voice.loadSettings() }
                            }
                        }
                    }
                }

                if !voice.error.isEmpty {
                    Section {
                        Text(voice.error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Voice settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task {
                await voice.loadSettings()
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func save(provider: String, voiceName: String) {
        guard !saving else { return }
        saving = true
        Task {
            await voice.updateSettings(provider: provider, voice: voiceName)
            saving = false
        }
    }
}
