import SwiftUI
import UIKit

/// Attachments waiting in a composer, drawn as tiles the way the desktop
/// composer draws them: images as cropped previews that open full screen,
/// other files as a tile with their name. Each keeps a visible remove button.
struct DraftAttachmentTiles: View {
    var attachments: [AttachmentUpload]
    var onRemove: (AttachmentUpload.ID) -> Void

    @State private var viewing: AttachmentUpload?

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(attachments) { attachment in
                        tile(for: attachment)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
                .padding(.vertical, 2)
            }
            .animation(.snappy(duration: 0.2), value: attachments.map(\.id))
            .fullScreenCover(item: $viewing) { attachment in
                DraftImageViewer(attachment: attachment)
            }
        }
    }

    @ViewBuilder
    private func tile(for attachment: AttachmentUpload) -> some View {
        let isImage = TranscriptImageKind.isImage(name: attachment.name, mimeType: attachment.mimeType)
        ZStack(alignment: .topTrailing) {
            if isImage {
                Button {
                    viewing = attachment
                } label: {
                    DraftImageThumbnail(attachment: attachment, side: DraftAttachmentTileMetrics.side)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Image, \(attachment.name)")
                .accessibilityHint("Opens the image")
            } else {
                DraftFileTile(attachment: attachment)
            }

            Button {
                onRemove(attachment.id)
            } label: {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: "doc")
                .font(.jazSystem(15, weight: .medium))
                .foregroundStyle(JazTheme.ink2)
            Spacer(minLength: 0)
            Text(attachment.name)
                .font(JazFont.ui(11, weight: .medium))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(formatSize(attachment.size))
                .font(JazFont.ui(10))
                .foregroundStyle(JazTheme.ink3)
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
        .accessibilityElement(children: .combine)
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
