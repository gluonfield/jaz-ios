import Foundation
import Observation

@MainActor
@Observable
final class AppServices {
    let backendSettings: BackendSettings
    let preferences: AppPreferences
    let deviceIdentity: DeviceIdentity
    let connection: ConnectionStore
    let sessions: SessionStore
    let feed: FeedStore
    let threadContext: ThreadContextStore
    let workspaceFiles: WorkspaceFileStore
    let skills: SkillCatalogStore
    let apps: MCPAppStore
    let plugins: PluginStore
    let navigation: NavigationStore
    let toasts: ToastStore
    let streams: StreamCoordinator
    let bots: BotStore
    let system: SystemIntegrationStore

    init() {
        let backendSettings = BackendSettings()
        let preferences = AppPreferences()
        let deviceIdentity = DeviceIdentity()
        let connection = ConnectionStore(settings: backendSettings, identity: deviceIdentity)
        let cache = StoredThreadCache(
            file: URL.cachesDirectory.appending(path: "thread-list.json"),
            server: { backendSettings.storedBaseURL() }
        )
        let sessions = SessionStore(connection: connection, cache: cache)
        let feed = FeedStore(connection: connection, sessions: sessions)
        let threadContext = ThreadContextStore(connection: connection)
        let workspaceFiles = WorkspaceFileStore(connection: connection)
        let skills = SkillCatalogStore(connection: connection)
        let apps = MCPAppStore(connection: connection)
        let plugins = PluginStore(connection: connection)
        let navigation = NavigationStore()
        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        let system = SystemIntegrationStore(
            connection: connection, navigation: navigation, sessions: sessions,
            bots: bots, preferences: preferences
        )

        self.backendSettings = backendSettings
        self.preferences = preferences
        self.deviceIdentity = deviceIdentity
        self.connection = connection
        self.sessions = sessions
        self.feed = feed
        self.threadContext = threadContext
        self.workspaceFiles = workspaceFiles
        self.skills = skills
        self.apps = apps
        self.plugins = plugins
        self.navigation = navigation
        self.toasts = toasts
        self.streams = streams
        self.bots = bots
        self.system = system
    }

    func signOut() {
        system.reset()
        streams.clear()
        toasts.clear()
        feed.reset()
        sessions.reset()
        threadContext.reset()
        workspaceFiles.reset()
        skills.reset()
        apps.reset()
        plugins.reset()
        bots.reset()
        navigation.clear()
        connection.signOut()
    }
}
