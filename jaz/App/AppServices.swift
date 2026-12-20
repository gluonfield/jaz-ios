import Foundation
import Observation

@MainActor
@Observable
final class AppServices {
    let backendSettings: BackendSettings
    let preferences: AppPreferences
    let connection: ConnectionStore
    let threadCache: any ThreadCache
    let projects: ProjectStore
    let cloudWorkspace: CloudWorkspaceStore
    let appLibrary: AppLibraryStore
    let sessions: SessionStore
    let feed: FeedStore
    let threadContext: ThreadContextStore
    let workspaceFiles: WorkspaceFileStore
    let skills: SkillCatalogStore
    let apps: MCPAppStore
    let plugins: PluginStore
    let navigation: NavigationStore
    let sharedPhotos = SharedPhotoDraft()
    let toasts: ToastStore
    let streams: StreamCoordinator
    let bots: BotStore
    let system: SystemIntegrationStore
    let dictation: BotDictationStore
    let liveVoice: LiveVoiceStore

    init(
        defaults: UserDefaults = .standard,
        session: URLSession? = nil,
        browserAuth: (any BrowserAuthenticating)? = nil,
        cacheFileURL: URL? = nil
    ) {
        let backendSettings = BackendSettings(defaults: defaults)
        let preferences = AppPreferences(defaults: defaults)
        let connection = ConnectionStore(settings: backendSettings, session: session, browserAuth: browserAuth)
        let resolvedCacheURL = cacheFileURL ?? URL.cachesDirectory.appending(path: "jaz-local-cache.sqlite")
        let cache = SQLiteThreadCache(
            fileURL: resolvedCacheURL,
            scope: { connection.cacheScopeKey }
        )
        let projects = ProjectStore(connection: connection, cache: cache)
        let cloudWorkspace = CloudWorkspaceStore(connection: connection, projectStore: projects)
        let appLibrary = AppLibraryStore(connection: connection, defaults: defaults)
        let sessions = SessionStore(connection: connection, cache: cache)
        let feed = FeedStore(connection: connection, sessions: sessions)
        let threadContext = ThreadContextStore(connection: connection)
        let workspaceFiles = WorkspaceFileStore(connection: connection)
        let skills = SkillCatalogStore(connection: connection)
        let apps = MCPAppStore(connection: connection)
        let plugins = PluginStore(connection: connection)
        let navigation = NavigationStore(defaults: defaults)
        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts, cache: cache)
        let system = SystemIntegrationStore(
            connection: connection, navigation: navigation, sessions: sessions,
            bots: bots, preferences: preferences, defaults: defaults
        )

        plugins.onGitHubAccountChange = { [weak cloudWorkspace] in
            cloudWorkspace?.invalidateGitHubRepos()
        }
        projects.onProjectDeleted = { [weak sessions] projectID in
            sessions?.clearSpaceID(projectID)
        }
        navigation.onWillOpenThread = { [weak sessions] id in
            sessions?.hydrateCachedThread(id: id)
        }
        navigation.onWillOpenProject = { [weak projects] id in
            projects?.hydrateProject(id: id)
            projects?.hydrateOverview(projectID: id)
        }
        connection.onScopeChange = { [weak sessions, weak bots, weak projects, weak cloudWorkspace] in
            ArtifactCatalog.clear()
            TranscriptImageStore.shared.reset()
            cloudWorkspace?.reset()
            sessions?.reloadForActiveScope()
            bots?.reloadForActiveScope()
            projects?.reloadForActiveScope()
        }

        self.backendSettings = backendSettings
        self.preferences = preferences
        self.connection = connection
        self.threadCache = cache
        self.projects = projects
        self.cloudWorkspace = cloudWorkspace
        self.appLibrary = appLibrary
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
        dictation = BotDictationStore(
            connection: connection, navigation: navigation, preferences: preferences, toasts: toasts
        )
        liveVoice = LiveVoiceStore(
            connection: connection, navigation: navigation, sessions: sessions, system: system
        )
    }

    @discardableResult
    func connect(rawURL: String, bearerToken: String? = nil, label: String? = nil) async -> String? {
        let parsed = BackendSettings.parseConnectURL(rawURL)
        let target = BackendSettings.normalizeBaseURL(parsed.url)
        guard !target.isEmpty else { return "Enter a server URL" }
        guard BackendSettings.isSecureConnection(target) else { return "Remote connections require HTTPS" }

        if !connection.baseURL.isEmpty && connection.baseURL != target {
            resetSessionState(purgeCache: false)
        }
        return await connection.connect(rawURL: rawURL, bearerToken: bearerToken, label: label)
    }

    func openURL(_ url: URL) async {
        if let link = BackendSettings.parseConnectDeepLink(url) {
            let target = BackendSettings.normalizeBaseURL(link.url)
            guard !target.isEmpty else {
                toasts.show("Enter a server URL", style: .danger)
                return
            }
            guard BackendSettings.isSecureConnection(target) else {
                toasts.show("Remote connections require HTTPS", style: .danger)
                return
            }
            connection.queueConnectConfirmation(origin: target)
            return
        }
        if dictation.open(url) {
            return
        }
        if liveVoice.open(url) {
            return
        }
        await system.open(url)
    }

    func confirmPendingConnect(_ explicitOrigin: String? = nil) async {
        let target = connection.takePendingConnect() ?? explicitOrigin
        guard let target else { return }
        if let error = await connect(rawURL: target),
           connection.status == .connected {
            toasts.show(error, style: .danger)
        }
    }

    func cancelPendingConnect() {
        connection.clearPendingConnect()
    }

    @discardableResult
    func signOut() -> Task<Void, Never> {
        purgeServerCaches(connection.baseURL)
        let cleanup = resetSessionState(purgeCache: true)
        return connection.signOut(after: cleanup)
    }

    @discardableResult
    func signOut(endpoint: SavedEndpoint) -> Task<Void, Never> {
        if endpoint.url == connection.baseURL {
            return signOut()
        }
        purgeServerCaches(endpoint.url)
        return connection.signOut(url: endpoint.url)
    }

    func removeEndpoint(_ endpoint: SavedEndpoint) {
        purgeServerCaches(endpoint.url)
        if endpoint.url == connection.baseURL {
            resetSessionState(purgeCache: true)
        }
        connection.removeEndpoint(url: endpoint.url)
    }

    func flushCache() async {
        await threadCache.flush()
    }

    private func purgeServerCaches(_ baseURL: String) {
        threadCache.purgeServer(baseURL)
        TranscriptImageStore.shared.reset()
        // Also clears the default disk store used by earlier image sessions.
        URLCache.shared.removeAllCachedResponses()
    }

    @discardableResult
    private func resetSessionState(purgeCache: Bool = true) -> Task<Void, Never> {
        let cleanup = system.reset()
        dictation.cancel()
        liveVoice.endActiveCall()
        streams.clear()
        toasts.clear()
        feed.reset()
        projects.reset()
        cloudWorkspace.reset()
        appLibrary.reset()
        sessions.reset(purgeDisk: purgeCache)
        threadContext.reset()
        workspaceFiles.reset()
        skills.reset()
        apps.reset()
        plugins.reset()
        bots.reset()
        navigation.clear()
        return cleanup
    }
}
