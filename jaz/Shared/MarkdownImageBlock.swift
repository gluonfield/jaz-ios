import SwiftUI
import UIKit

/// A markdown image: thread files, same-origin and third-party web pictures,
/// SVGs and data URIs all load through `TranscriptImageStore` with downsampling,
/// in-flight deduplication, native loading feedback and tap-to-retry.
struct MarkdownImageBlock: View {
    private struct ExternalOpenAction {
        var menuTitle: String
        var menuIcon: String
        var fallbackTitle: String
        var fallbackDetail: String
        var fallbackIcon: String
        var accessibilityLabel: String
        var perform: () -> Void
    }

    @State private var showingImage = false
    @Environment(\.transcriptSessionID) private var sessionID
    @Environment(\.markdownFilePath) private var documentPath

    var alt: String
    var source: String
    var title: String?
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var imageStore: TranscriptImageStore = .shared
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    private var trimmedSource: String {
        source.trimmed
    }

    private var url: URL? {
        URL(string: trimmedSource)
    }

    private var previewURL: URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    private var fileReference: FileReference? {
        let trimmed = trimmedSource
        guard previewURL == nil,
              !trimmed.isEmpty,
              !trimmed.lowercased().hasPrefix("data:")
        else { return nil }
        let relative = !trimmed.contains("://") &&
            (trimmed.contains("/") || TranscriptImageKind.hasImageExtension(trimmed) || TranscriptImageKind.hasSVGExtension(trimmed))
        guard trimmed.hasPrefix("/") ||
            trimmed.lowercased().hasPrefix("file://") ||
            relative
        else { return nil }
        guard var reference = FileReferenceParser.parseLoose(trimmed) else { return nil }
        // Markdown image destinations are URL-escaped (`my%20plot.png`);
        // `file://` URLs were already decoded by the parser.
        if !trimmed.lowercased().hasPrefix("file://") {
            reference.path = reference.path.removingPercentEncoding ?? reference.path
        }
        if let documentPath {
            return DocumentFileResolver.resolve(reference, relativeTo: documentPath)
        }
        return reference
    }

    /// Resolves any loadable image destination into a `TranscriptImageSource`
    /// so every inline image shares caching, downsampling and in-flight coalescing.
    private var storedSource: TranscriptImageSource? {
        let trimmed = trimmedSource
        let lower = trimmed.lowercased()
        if lower.hasPrefix("data:image/svg+xml") {
            return .webSVG(trimmed)
        }
        if lower.hasPrefix("data:image/") {
            return .dataURI(trimmed)
        }
        if let previewURL {
            return .webImage(previewURL)
        }
        if let fileReference, let sessionID {
            return .sessionFile(sessionID: sessionID, path: fileReference.path)
        }
        return nil
    }

    private var openAction: ExternalOpenAction? {
        if let previewURL {
            return ExternalOpenAction(
                menuTitle: "Open link",
                menuIcon: "safari",
                fallbackTitle: "Open image",
                fallbackDetail: previewURL.absoluteString,
                fallbackIcon: "photo",
                accessibilityLabel: accessibilityLabel,
                perform: { onOpenWebURL(previewURL) }
            )
        }
        if let fileReference {
            return ExternalOpenAction(
                menuTitle: "Open file",
                menuIcon: "doc.text.magnifyingglass",
                fallbackTitle: "Open image reference",
                fallbackDetail: fileReference.display,
                fallbackIcon: "doc.text.magnifyingglass",
                accessibilityLabel: "Open \(fileReference.display)",
                perform: { onOpenFileReference(fileReference) }
            )
        }
        return nil
    }

    private var caption: String? {
        if let title, !title.isEmpty { return title }
        if !alt.isEmpty { return alt }
        return nil
    }

    private var viewerName: String {
        caption
            ?? fileReference.map { ($0.path as NSString).lastPathComponent }
            ?? previewURL?.lastPathComponent.nilIfEmpty
            ?? "Image"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let storedSource {
                TranscriptImageLoader(source: storedSource, tier: .inline, store: imageStore) { phase, retry in
                    switch phase {
                    case let .loaded(image):
                        Button {
                            showingImage = true
                        } label: {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
                                .overlay(imageOutline)
                                .frame(maxWidth: .infinity, maxHeight: 280, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if let openAction {
                                Button(action: openAction.perform) {
                                    Label(openAction.menuTitle, systemImage: openAction.menuIcon)
                                }
                            }
                        }
                        .accessibilityLabel(accessibilityLabel)
                    case .loading:
                        imagePlaceholder
                    case .failed:
                        failedCard(retry: retry)
                    }
                }
                .fullScreenCover(isPresented: $showingImage) {
                    let image = TranscriptViewerImage(
                        source: storedSource,
                        name: viewerName
                    )
                    TranscriptImageViewer(images: [image], selection: image.id, store: imageStore)
                }
            } else {
                fallbackRow
            }

            if let caption {
                MarkdownProseText(
                    text: caption,
                    fontSize: fontSize - 1,
                    foreground: JazTheme.ink3,
                    findHighlight: findHighlight,
                    onOpenFileReference: onOpenFileReference,
                    onOpenWebURL: onOpenWebURL
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var imagePlaceholder: some View {
        let shape = RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
        return ImageLoadingPlaceholderSurface()
            .frame(maxWidth: .infinity, minHeight: 154, maxHeight: 154)
            .clipShape(shape)
            .overlay {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(JazTheme.ink3)
                    Text("Loading image")
                        .font(JazFont.ui(12, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                        .liveShimmer(active: true)
                }
            }
            .overlay(imageOutline)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(loadingAccessibilityLabel)
            .accessibilityIdentifier("markdown-image-loading")
    }

    private func failedCard(retry: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button(action: retry) {
                HStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.jazSystem(15, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Couldn't load image")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Text("Tap to retry")
                            .font(JazFont.ui(11, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.clockwise")
                        .font(.jazSystem(13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(failedAccessibilityLabel)
            .accessibilityHint("Retries loading the image")
            .accessibilityIdentifier("markdown-image-retry")

            if let openAction {
                Rectangle()
                    .fill(JazTheme.border)
                    .frame(width: 0.5, height: 28)
                Button(action: openAction.perform) {
                    Text("Open")
                        .font(JazFont.ui(12, weight: .medium))
                        .foregroundStyle(JazTheme.ink2)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel(openAction.accessibilityLabel)
            }
        }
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
    private var fallbackRow: some View {
        if let openAction {
            Button(action: openAction.perform) {
                fallbackContent(
                    title: openAction.fallbackTitle,
                    detail: openAction.fallbackDetail,
                    icon: openAction.fallbackIcon
                )
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(openAction.accessibilityLabel)
        } else {
            fallbackContent(title: "Image unavailable", detail: source, icon: "photo")
        }
    }

    private func fallbackContent(title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.jazSystem(13, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(detail)
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }

    private var imageOutline: some View {
        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
            .strokeBorder(markdownImageOutlineColor, lineWidth: 1)
    }

    private var loadingAccessibilityLabel: String {
        if let caption {
            return "Loading image, \(caption)"
        }
        return "Loading image"
    }

    private var failedAccessibilityLabel: String {
        if let caption {
            return "Couldn't load image, \(caption)"
        }
        return "Couldn't load image"
    }

    private var accessibilityLabel: String {
        if let caption {
            return "Open image, \(caption)"
        }
        return "Open image"
    }
}

private let markdownImageOutlineColor = Color(uiColor: UIColor { trait in
    trait.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.1)
        : UIColor.black.withAlphaComponent(0.1)
})
