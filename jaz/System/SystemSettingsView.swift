import SwiftUI
import UIKit
import UserNotifications

struct SystemSettingsView: View {
    @Environment(SystemIntegrationStore.self) private var system
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var system = system
        NavigationStack {
            Form {
                Section {
                    if system.supportsPush {
                        Toggle("Notifications", isOn: $system.notificationsEnabled)
                            .onChange(of: system.notificationsEnabled) { _, _ in
                                Task {
                                    await system.activate()
                                }
                            }
                        if system.notificationsEnabled && system.notificationStatus == .denied {
                            Button("Allow Notifications in Settings", action: openSettings)
                        }
                        if system.notificationsEnabled && !system.serverConfigured {
                            Text("Your server needs Apple push configured to deliver notifications while Jaz is closed.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(system.isCloud
                             ? "Push notifications aren’t available for Cloud workspaces yet."
                             : "Push notifications aren’t supported by this server.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle("Live Activities", isOn: $system.progressEnabled)
                        .accessibilityIdentifier("system-live-activities")
                        .onChange(of: system.progressEnabled) { _, _ in
                            system.syncProgress()
                        }
                } footer: {
                    Text("Briefly show completed work in bots and chats.")
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Live Voice", systemImage: "waveform")
                        Text("Choose Talk to Jaz to start live voice with your primary bot. Jaz opens its chat when live voice is unavailable.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Dictate and Send", systemImage: "mic")
                        Text("Use Start Dictation to record and review a message in Jaz. To stay in your current app, use Dictate Text followed by Send Message to Jaz. Choose a bot, choose Ask Each Time, or leave Bot blank to use your primary bot.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Vocal Shortcuts")
                } footer: {
                    Text("In iPhone Settings, go to Accessibility → Vocal Shortcuts to assign “Hey Jaz” to either shortcut. If Talk to Jaz is missing, add it to a one-action shortcut. You can also assign Talk to Jaz to the Action Button.")
                }
                if !system.error.isEmpty {
                    Section {
                        Text(system.error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("Retry") {
                            Task {
                                await system.activate()
                            }
                        }
                    }
                }
            }
            .tint(.primary)
            .toggleStyle(.systemGreen)
            .navigationTitle("Notifications & Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task { await system.activate() }
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return
        }
        UIApplication.shared.open(url)
    }
}
