import CryptoKit
import SwiftUI

extension ActivityAvatar {
    /// Draws a bot's face, or a group's first two, for a Live Activity to show.
    /// The file is named from its pixels, so one face is one file.
    @MainActor
    static func save(_ avatars: [BotAvatar]) -> String? {
        guard !avatars.isEmpty else { return nil }
        let renderer = ImageRenderer(content: BotAvatarStack(avatars: avatars, size: 48).environment(\.deviceTilt, .level))
        renderer.scale = 3
        guard let png = renderer.uiImage?.pngData() else { return nil }
        let name = SHA256.hash(data: png).prefix(12).map { String(format: "%02x", $0) }.joined() + ".png"
        guard let file = file(name) else { return nil }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: file)
            return name
        } catch {
            return nil
        }
    }
}
