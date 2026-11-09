import SwiftUI

/// Where the voice screen's parts rest, and how the one voice face travels
/// between the full voice screen (progress 0) and the chat (progress 1).
struct LiveVoiceStage {
    static let chatFaceSize: CGFloat = 44
    /// Space around the face that also picks it up.
    static let faceInset = CGSize(width: 40, height: 16)
    /// The strip the chat leaves clear for the face.
    static let chatBandHeight = chatFaceSize + 2 * faceInset.height

    private static let panelSpacing: CGFloat = 24
    private static let panelMaxWidth: CGFloat = 360
    private static let maxSettleVelocity = 8.0
    private static let stillAfter: TimeInterval = 0.15

    let voiceFaceSize: CGFloat
    /// The live text beside or below the face on the full voice screen.
    let panel: CGRect
    private let voiceFaceCenter: CGPoint
    private let chatFaceCenter: CGPoint

    init(bounds: CGSize) {
        let inset = Self.faceInset
        chatFaceCenter = CGPoint(x: bounds.width / 2, y: bounds.height - Self.chatBandHeight / 2)
        if bounds.height < 360 {
            let size = min(bounds.height * 0.7, 180) * 0.8
            let faceWidth = size + 2 * inset.width
            let panelWidth = max(0, min(Self.panelMaxWidth, bounds.width - 48 - faceWidth - Self.panelSpacing))
            let left = (bounds.width - faceWidth - Self.panelSpacing - panelWidth) / 2
            voiceFaceSize = size
            voiceFaceCenter = CGPoint(x: left + faceWidth / 2, y: bounds.height / 2)
            panel = CGRect(x: left + faceWidth + Self.panelSpacing, y: 0, width: panelWidth, height: bounds.height)
        } else {
            let size = min(bounds.width * 0.56, 320) * 0.8
            let faceHeight = size + 2 * inset.height
            let panelHeight = max(0, min(bounds.height * 0.32, 200, bounds.height - faceHeight - Self.panelSpacing - 16))
            let panelWidth = min(Self.panelMaxWidth, bounds.width - 56)
            let top = (bounds.height - faceHeight - Self.panelSpacing - panelHeight) / 2
            voiceFaceSize = size
            voiceFaceCenter = CGPoint(x: bounds.width / 2, y: top + faceHeight / 2)
            panel = CGRect(
                x: (bounds.width - panelWidth) / 2,
                y: top + faceHeight + Self.panelSpacing,
                width: panelWidth,
                height: panelHeight
            )
        }
    }

    /// Finger-tracking: a point of drag moves the face a point down the screen.
    private var travel: CGFloat {
        max(Self.chatFaceSize, chatFaceCenter.y - voiceFaceCenter.y)
    }

    func progress(chatShown: Bool, drag: CGFloat) -> CGFloat {
        min(1, max(0, (chatShown ? 1 : 0) + drag / travel))
    }

    func faceCenter(at progress: CGFloat) -> CGPoint {
        CGPoint(
            x: voiceFaceCenter.x + (chatFaceCenter.x - voiceFaceCenter.x) * progress,
            y: voiceFaceCenter.y + (chatFaceCenter.y - voiceFaceCenter.y) * progress
        )
    }

    func faceSize(at progress: CGFloat) -> CGFloat {
        voiceFaceSize + (Self.chatFaceSize - voiceFaceSize) * progress
    }

    /// The live text clears before the chat fades in, so the two never overlap.
    func liveTextOpacity(at progress: CGFloat) -> CGFloat {
        max(0, 1 - progress * 3)
    }

    func chatOpacity(at progress: CGFloat) -> CGFloat {
        max(0, (progress * 3 - 1) / 2)
    }

    /// Where a released face goes, and the spring's starting speed as a share of
    /// the remaining distance per second. A moving finger throws the face; one
    /// that has stopped leaves it to the nearer end.
    func release(
        chatShown: Bool,
        drag: CGFloat,
        predictedDrag: CGFloat,
        fingerVelocity: CGFloat,
        stillFor: TimeInterval
    ) -> (toChat: Bool, velocity: Double) {
        let moving = stillFor < Self.stillAfter
        let toChat = progress(chatShown: chatShown, drag: moving ? predictedDrag : drag) > 0.5
        let remaining = (toChat ? 1 : 0) - progress(chatShown: chatShown, drag: drag)
        guard moving, remaining != 0 else {
            return (toChat, 0)
        }
        return (toChat, min(Self.maxSettleVelocity, max(0, Double(fingerVelocity / travel / remaining))))
    }
}
