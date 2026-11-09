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
                            ForEach(settings.providers.filter { $0.availableOnIOS || $0.id == "claude" || $0.id == settings.provider }) { provider in
                                Text(provider.label)
                                    .tag(provider.id)
                                    .disabled(!provider.availableOnIOS && provider.id != "claude")
                            }
                        }
                        .disabled(voice.settingsBusy)

                        if let reason = settings.unavailableOnIOSReason
                            ?? settings.providers.first(where: { $0.id == settings.provider && !$0.available })?.reason {
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Voice connection")
                    } footer: {
                        Text("Shared by all apps on this backend. Claude uses the sign-in on your connected Jaz desktop app. Configure OpenAI Account in backend Settings → Agents → Codex, or OpenAI API in Settings → Model Providers.")
                    }

                    if settings.unavailableOnIOSReason == nil {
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
