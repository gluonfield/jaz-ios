import SwiftUI

@main
struct jazApp: App {
    @State private var services = AppServices()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services)
                .environment(services.connection)
                .environment(services.sessions)
                .environment(services.feed)
                .environment(services.threadContext)
                .environment(services.workspaceFiles)
                .environment(services.skills)
                .environment(services.apps)
                .environment(services.navigation)
                .environment(services.toasts)
                .environment(services.streams)
                .environment(services.bots)
                .environment(services.preferences)
                .tint(JazTheme.primary)
                .font(JazFont.ui(15))
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    handleOpenURL(url)
                }
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard let deepLink = JazDeepLink.parse(url) else { return }
        services.navigation.open(deepLink)
    }
}
