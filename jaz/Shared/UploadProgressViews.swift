import SwiftUI

/// How much of an upload has left the phone, as a ring that fills.
struct UploadProgressRing: View {
    var fraction: Double
    var diameter: CGFloat = 28
    var lineWidth: CGFloat = 3
    var tint: Color = .white

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.3), lineWidth: lineWidth)
            Circle()
                // A sliver shows before the first bytes go, so the ring reads as one filling.
                .trim(from: 0, to: max(0.03, fraction))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: diameter, height: diameter)
        .animation(.linear(duration: 0.2), value: fraction)
        .accessibilityHidden(true)
    }
}

/// The progress of a file in a sent message that is still uploading. A
/// message uploading from elsewhere has none to show, and draws nothing.
struct SentUploadProgress: View {
    @Environment(AttachmentUploadStore.self) private var uploads: AttachmentUploadStore?
    var uploadID: String
    var diameter: CGFloat = 28
    var lineWidth: CGFloat = 3
    var tint: Color = .white

    var body: some View {
        if case let .uploading(fraction)? = uploads?.transfer(for: uploadID)?.state {
            UploadProgressRing(fraction: fraction, diameter: diameter, lineWidth: lineWidth, tint: tint)
        }
    }
}

extension AttachmentTransferState {
    /// What a tile says of the upload, for VoiceOver and a file's caption.
    var caption: String? {
        switch self {
        case let .uploading(fraction): "Uploading \(Int(fraction * 100))%"
        case .failed: "Failed · Tap to retry"
        case .uploaded: nil
        }
    }

    var failure: String? {
        if case let .failed(message) = self { return message }
        return nil
    }
}
