import SwiftUI
import UIKit

/// Attachments waiting in a composer, drawn as tiles the way the desktop
/// composer draws them: images as cropped previews that open full screen,
/// other files as a tile with their name. Each shows its upload as it goes
/// and keeps a visible remove button; one that failed is tapped to retry.
struct DraftAttachmentTiles: View {
    /// Where the files' uploads are followed. A composer whose thread does
    /// not exist yet has none, and its tiles show the files alone.
    @Environment(AttachmentUploadStore.self) private var uploads: AttachmentUploadStore?
    var attachments: [AttachmentUpload]
    var onRemove: (AttachmentUpload.ID) -> Void

    @State private var viewing: AttachmentUpload?

    var body: some View {
        if !attachments.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { attachment in
                            DraftAttachmentTile(
                                attachment: attachment,
                                transfer: uploads?.transfer(for: attachment.id),
                                onOpen: { viewing = attachment },
                                onRetry: { uploads?.retry(attachment.id) },
                                onRemove: { onRemove(attachment.id) }
                            )
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                    .padding(.vertical, 2)
                }
                DraftUploadFailure(transfers: attachments.compactMap { uploads?.transfer(for: $0.id) })
            }
            .animation(.snappy(duration: 0.2), value: attachments.map(\.id))
            .fullScreenCover(item: $viewing) { attachment in
                DraftImageViewer(attachment: attachment)
            }
        }
    }
}

/// One waiting file. It reads its own upload, so progress redraws it alone.
private struct DraftAttachmentTile: View {
    var attachment: AttachmentUpload
    var transfer: AttachmentTransfer?
    var onOpen: () -> Void
    var onRetry: () -> Void
    var onRemove: () -> Void

    var body: some View {
        let state = transfer?.state
        let failed = state?.failure != nil
        let isImage = TranscriptImageKind.isImage(name: attachment.name, mimeType: attachment.mimeType)
        ZStack(alignment: .topTrailing) {
            Button(action: failed ? onRetry : onOpen) {
                if isImage {
                    DraftImageThumbnail(attachment: attachment, side: DraftAttachmentTileMetrics.side)
                        .overlay { DraftImageUploadCover(state: state) }
                        .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
                } else {
                    DraftFileTile(attachment: attachment, state: state)
                }
            }
            .buttonStyle(PressableButtonStyle())
            // A file has nothing to open; its tile acts only to retry.
            .allowsHitTesting(isImage || failed)
            .accessibilityRemoveTraits(isImage || failed ? [] : .isButton)
            .accessibilityLabel(
                [isImage ? "Image" : nil, attachment.name, state?.caption].compactMap { $0 }.joined(separator: ", ")
            )
            .accessibilityHint(failed ? "Retries the upload" : isImage ? "Opens the image" : "")

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.jazSystem(9, weight: .bold))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(JazTheme.bg.opacity(0.92)))
                    .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(attachment.name)")
        }
    }
}

/// What lies over a picture while it uploads, and when it did not arrive.
private struct DraftImageUploadCover: View {
    var state: AttachmentTransferState?

    var body: some View {
        ZStack {
            switch state {
            case let .uploading(fraction):
                Color.black.opacity(0.35)
                UploadProgressRing(fraction: fraction)
            case .failed:
                Color.black.opacity(0.5)
                Image(systemName: "arrow.clockwise")
                    .font(.jazSystem(13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(JazTheme.danger))
            case .uploaded, nil:
                EmptyView()
            }
        }
        .animation(.easeOut(duration: 0.2), value: phase)
    }

    /// Which of its looks the cover has, whatever the progress within one.
    private var phase: Int {
        switch state {
        case .uploading: 1
        case .failed: 2
        case .uploaded, nil: 0
        }
    }
}

/// Why a file did not upload, under the tiles; its tile marks which.
private struct DraftUploadFailure: View {
    var transfers: [AttachmentTransfer]

    var body: some View {
        if let message = transfers.lazy.compactMap(\.state.failure).first {
            Text("Upload failed: \(message)")
                .font(JazFont.ui(11))
                .foregroundStyle(JazTheme.danger)
                .lineLimit(2)
                .transition(.opacity)
        }
    }
}

private enum DraftAttachmentTileMetrics {
    static let side: CGFloat = 76
    static let fileWidth: CGFloat = 132
}

/// A cropped preview decoded off the main thread at the tile's pixel size.
private struct DraftImageThumbnail: View {
    var attachment: AttachmentUpload
    var side: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
        Color.clear
            .frame(width: side, height: side)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Rectangle()
                        .fill(JazTheme.surface)
                }
            }
            .clipShape(shape)
            .overlay(TranscriptImageOutline(cornerRadius: JazTheme.radiusControl))
            .contentShape(shape)
            .animation(.easeOut(duration: 0.15), value: image != nil)
            .task(id: attachment.id) {
                let data = attachment.data
                let pixels = Int(side * displayScale)
                image = await Task.detached(priority: .userInitiated) {
                    TranscriptImageStore.downsample(data, maxPixelSize: pixels)
                }.value
            }
    }
}

private struct DraftFileTile: View {
    var attachment: AttachmentUpload
    var state: AttachmentTransferState?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            icon
                .frame(height: 18)
            Spacer(minLength: 0)
            Text(attachment.name)
                .font(JazFont.ui(11, weight: .medium))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(state?.caption ?? formatSize(attachment.size))
                .font(JazFont.ui(10))
                .monospacedDigit()
                .foregroundStyle(state?.failure == nil ? JazTheme.ink3 : JazTheme.danger)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.2), value: state?.caption)
        }
        .padding(10)
        .frame(width: DraftAttachmentTileMetrics.fileWidth, height: DraftAttachmentTileMetrics.side, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case let .uploading(fraction):
            UploadProgressRing(fraction: fraction, diameter: 15, lineWidth: 2, tint: JazTheme.ink2)
        case .failed:
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.jazSystem(15, weight: .medium))
                .foregroundStyle(JazTheme.danger)
        case .uploaded, nil:
            Image(systemName: "doc")
                .font(.jazSystem(15, weight: .medium))
                .foregroundStyle(JazTheme.ink2)
        }
    }
}

/// Full-screen, zoomable view of an image that has not been sent yet.
private struct DraftImageViewer: View {
    var attachment: AttachmentUpload

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            if let image {
                ZoomableImageScrollView(image: image, selected: true, onZoomChange: { _ in })
                    .ignoresSafeArea()
            }
        }
        .overlay(alignment: .topLeading) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.jazSystem(16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close")
            .padding(.horizontal, 8)
        }
        .overlay(alignment: .bottom) {
            Text("\(attachment.name) · \(formatSize(attachment.size))")
                .font(JazFont.ui(12))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
        }
        .statusBarHidden()
        .preferredColorScheme(.dark)
        .task(id: attachment.id) {
            let data = attachment.data
            image = await Task.detached(priority: .userInitiated) {
                TranscriptImageStore.downsample(data, maxPixelSize: TranscriptImageTier.full.rawValue)
            }.value
        }
    }
}
