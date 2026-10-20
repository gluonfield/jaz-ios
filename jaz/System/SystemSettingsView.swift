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
                }
                Section {
                    Toggle("Live Activities", isOn: $system.progressEnabled)
                        .accessibilityIdentifier("system-live-activities")
                        .onChange(of: system.progressEnabled) { _, _ in
                            Task {
                                await system.syncProgress()
                            }
                        }
                } footer: {
                    Text("Follow work in bots and chats on the Lock Screen and Dynamic Island.")
                }
                Section("Action Button") {
                    Text("In iPhone Settings, assign Talk to Jaz to the Action Button. It starts voice with your primary bot, or opens its chat when voice is unavailable.")
                        .font(.subheadline)
                    Text("Use Talk to Conversation in Shortcuts to choose another bot or chat.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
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
