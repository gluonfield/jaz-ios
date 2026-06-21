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
    let threadSearch: ThreadSearchStore
    let threadContext: ThreadContextStore
    let workspaceFiles: WorkspaceFileStore
    let skills: SkillCatalogStore
    let navigation: NavigationStore
    let toasts: ToastStore
    let streams: StreamCoordinator

    init() {
        let backendSettings = BackendSettings()
        let preferences = AppPreferences()
        let deviceIdentity = DeviceIdentity()
        let connection = ConnectionStore(settings: backendSettings, identity: deviceIdentity)
        let cache = InMemoryThreadCache()
        let sessions = SessionStore(connection: connection, cache: cache)
        let threadSearch = ThreadSearchStore(connection: connection)
        let threadContext = ThreadContextStore(connection: connection)
        let workspaceFiles = WorkspaceFileStore(connection: connection)
        let skills = SkillCatalogStore(connection: connection)
        let navigation = NavigationStore()
        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)

        self.backendSettings = backendSettings
        self.preferences = preferences
        self.deviceIdentity = deviceIdentity
        self.connection = connection
        self.sessions = sessions
        self.threadSearch = threadSearch
        self.threadContext = threadContext
        self.workspaceFiles = workspaceFiles
        self.skills = skills
        self.navigation = navigation
        self.toasts = toasts
        self.streams = streams
    }

    func signOut() {
        streams.clear()
        toasts.clear()
        sessions.reset()
        threadSearch.reset()
        threadContext.reset()
        workspaceFiles.reset()
        skills.reset()
        navigation.clear()
        connection.signOut()
    }
}
