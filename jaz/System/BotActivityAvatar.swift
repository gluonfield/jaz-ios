import SwiftUI

extension ActivityAvatar {
    /// Draws a bot's face, or a group's first two, for a Live Activity to show.
    @MainActor
    static func save(_ avatars: [BotAvatar]) -> String? {
        guard !avatars.isEmpty else { return nil }
        let renderer = ImageRenderer(content: BotAvatarStack(avatars: avatars, size: 48))
        renderer.scale = 3
        return renderer.uiImage?.pngData().flatMap(save)
    }
}
