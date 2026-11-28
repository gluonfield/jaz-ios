import Foundation

/// The faces Live Activities draw. The widget extension cannot reach the app's
/// bots, so the app draws each face into the shared container's caches and an
/// activity carries the file's name. An activity may outlive the app, so the
/// files are left for iOS to clear.
nonisolated enum ActivityAvatar {
    static func file(_ name: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SystemActionStore.suite)?
            .appending(path: "Library/Caches/activity-avatars", directoryHint: .isDirectory)
            .appending(path: name)
    }
}
