import AppIntents
import SwiftUI
import UIKit

@main
struct jazApp: App {
    @UIApplicationDelegateAdaptor(SystemAppDelegate.self) private var appDelegate
    @State private var services: AppServices
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let services = AppServices()
        _services = State(initialValue: services)
        let connection = services.connection
        let dictation = services.dictation
        AppDependencyManager.shared.add(dependency: connection)
        AppDependencyManager.shared.add(dependency: dictation)
        let liveVoice = services.liveVoice
        TalkToJazIntent.startVoice = { try await liveVoice.startPrimaryBot(intentStartedAt: $0) }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services: services)
                .tint(JazTheme.primary)
                .font(JazFont.ui(15))
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    Task { await services.openURL(url) }
                }
                .task(id: services.connection.status == .connected) {
                    await services.system.openPendingAction()
                    guard services.connection.status == .connected else { return }
                    await services.system.activate()
                }
                .task(id: services.system.conversations) {
                    services.system.syncConversations()
                }
                .onChange(of: scenePhase) { _, phase in
                    SystemVisibility.conversationID = phase == .active ? visibleConversationID : nil
                    if phase == .background {
                        services.system.scheduleCompletionRefresh()
                        Task {
                            await services.flushCache()
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    Task {
                        await services.system.openPendingAction()
                        await services.system.activate()
                        services.system.syncConversations()
                    }
                    Task { await services.connection.handleDidBecomeActive() }
                }
                .onChange(of: visibleConversationID, initial: true) { _, _ in
                    SystemVisibility.conversationID = scenePhase == .active ? visibleConversationID : nil
                }
                .onReceive(NotificationCenter.default.publisher(for: SystemActionStore.requested)) { _ in
                    Task { await services.system.openPendingAction() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .jazPushRegistrationFailed)) { notification in
                    if let message = notification.object as? String {
                        services.system.registrationFailed(message)
                    }
                }
        }
        .backgroundTask(.appRefresh(CompletionRefresh.identifier)) { [services] in
            await services.system.refreshCompletions()
            await services.flushCache()
        }
    }

    private var visibleConversationID: String? {
        if let voice = services.navigation.primaryVoice {
            return voice.botID
        }
        switch services.navigation.route {
        case let .session(id), let .bot(id): return id
        default: return nil
        }
    }
}

extension View {
    /// Gives a view every store the app's screens read.
    func environment(services: AppServices) -> some View {
        self
            .environment(services)
            .environment(services.connection)
            .environment(services.projects)
            .environment(services.cloudWorkspace)
            .environment(services.appLibrary)
            .environment(services.sessions)
            .environment(services.sessions.uploads)
            .environment(services.feed)
            .environment(services.threadContext)
            .environment(services.workspaceFiles)
            .environment(services.skills)
            .environment(services.apps)
            .environment(services.plugins)
            .environment(services.navigation)
            .environment(services.toasts)
            .environment(services.streams)
            .environment(services.bots)
            .environment(services.preferences)
            .environment(services.system)
            .environment(services.dictation)
            .environment(services.liveVoice)
    }
}
