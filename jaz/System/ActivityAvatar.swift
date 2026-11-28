import CryptoKit
import Foundation

/// The faces Live Activities draw. The widget extension cannot reach the app's
/// bots, so the app draws each face into the shared container's caches and an
/// activity carries the file's name. An activity may outlive the app, so the
/// files are left for iOS to clear.
nonisolated enum ActivityAvatar {
    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SystemActionStore.suite)?
            .appending(path: "Library/Caches/activity-avatars", directoryHint: .isDirectory)
    }

    static func file(_ name: String) -> URL? {
        directory?.appending(path: name)
    }

    /// Saves a face under a name made from its pixels, so one face is one file.
    static func save(_ png: Data) -> String? {
        let name = SHA256.hash(data: png).prefix(12).map { String(format: "%02x", $0) }.joined() + ".png"
        guard let directory, let file = file(name) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try png.write(to: file)
            return name
        } catch {
            return nil
        }
    }
}
