import SwiftUI

struct LiveVoiceSettingsView: View {
    var voice: LiveVoiceSession
    @Environment(\.dismiss) private var dismiss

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
                    .disabled(voice.phase != .listening)
                }

                if let settings = voice.settings {
                    let allowClaude = voice.endpoints.supportsClaudeRelay
                    Section {
                        Picker("Connection", selection: Binding(
                            get: { settings.provider },
                            set: { provider in
                                save(provider: provider, voiceName: "")
                            }
                        )) {
                            ForEach(settings.providers.filter { $0.available || (allowClaude && $0.id == "claude") || $0.id == settings.provider }) { provider in
                                Text(provider.label)
                                    .tag(provider.id)
                                    .disabled(!provider.available && !(allowClaude && provider.id == "claude"))
                            }
                        }
                        .disabled(voice.settingsBusy)

                        if let reason = settings.unavailableReason {
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Voice connection")
                    } footer: {
                        Text(voice.endpoints.isCloud
                             ? "Shared across your Jaz Cloud devices. Configure OpenAI Account in Settings → Agents → Codex, or OpenAI API in Org Admin → API Keys."
                             : "Shared by all apps on this backend. Claude uses the sign-in on your connected Jaz desktop app. Configure OpenAI Account in backend Settings → Agents → Codex, or OpenAI API in Settings → Model Providers.")
                    }

                    if settings.unavailableReason == nil {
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
                                .disabled(voice.settingsBusy)
                                .accessibilityValue(settings.voice == name ? "Selected" : "")
                            }
                        } header: {
                            Text("Speaking voice")
                        } footer: {
                            Text("Changes apply to your next voice conversation.")
                        }
                    }
                } else {
                    Section {
                        if voice.settingsError.isEmpty {
                            Text("Loading voices…")
                                .liveShimmer()
                        } else {
                            Button("Try loading voices again") {
                                Task { await voice.loadSettings() }
                            }
                        }
                    }
                }

                if !voice.settingsError.isEmpty {
                    Section {
                        Text(voice.settingsError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .toggleStyle(.systemGreen)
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
        Task {
            await voice.updateSettings(provider: provider, voice: voiceName)
        }
    }
}
