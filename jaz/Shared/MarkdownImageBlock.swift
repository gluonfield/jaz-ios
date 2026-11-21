import SwiftUI
import UIKit

/// A markdown image: a file in the thread or an SVG drawn through the image
/// store, any other web picture loaded as it is, with its caption under it.
struct MarkdownImageBlock: View {
    @State private var showingImage = false
    @Environment(\.transcriptSessionID) private var sessionID
    @Environment(\.markdownFilePath) private var documentPath

    var alt: String
    var source: String
    var title: String?
    var fontSize: CGFloat
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    private var url: URL? {
        URL(string: source)
    }

    private var previewURL: URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    private var fileReference: FileReference? {
        let trimmed = source.trimmed
        guard previewURL == nil, !trimmed.isEmpty else { return nil }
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

    /// What the image store draws: a file in the thread, or an SVG the web
    /// loads from its own address, which `AsyncImage` cannot decode.
    private var storedSource: TranscriptImageSource? {
        let trimmed = source.trimmed
        if trimmed.lowercased().hasPrefix("data:image/svg+xml") {
            return .webSVG(trimmed)
        }
        if let previewURL {
            return TranscriptImageKind.hasSVGExtension(previewURL.path) ? .webSVG(previewURL.absoluteString) : nil
        }
        if let fileReference, let sessionID {
            return .sessionFile(sessionID: sessionID, path: fileReference.path)
        }
        return nil
    }

    private var caption: String? {
        if let title, !title.isEmpty { return title }
        if !alt.isEmpty { return alt }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let storedSource {
                TranscriptImageLoader(source: storedSource, tier: .inline) { phase in
                    switch phase {
                    case let .loaded(image):
                        Button {
                            if let previewURL {
                                onOpenWebURL(previewURL)
                            } else {
                                showingImage = true
                            }
                        } label: {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
                                .overlay(imageOutline)
                                .frame(maxWidth: .infinity, maxHeight: 280, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(accessibilityLabel)
                    case .loading:
                        imagePlaceholder
                    case .failed:
                        fallbackRow
                    }
                }
                .fullScreenCover(isPresented: $showingImage) {
                    let image = TranscriptViewerImage(
                        source: storedSource,
                        name: caption ?? fileReference.map { ($0.path as NSString).lastPathComponent } ?? "Image"
                    )
                    TranscriptImageViewer(images: [image], selection: image.id)
                }
            } else if let previewURL {
                Button {
                    onOpenWebURL(previewURL)
                } label: {
                    AsyncImage(
                        url: previewURL,
                        transaction: Transaction(animation: .easeOut(duration: 0.18))
                    ) { phase in
                        imagePhaseView(phase)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel)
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

    @ViewBuilder
    private func imagePhaseView(_ phase: AsyncImagePhase) -> some View {
        switch phase {
        case let .success(image):
            image
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 280, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
                .overlay(imageOutline)
        case .failure:
            fallbackRow
        case .empty:
            imagePlaceholder
        @unknown default:
            imagePlaceholder
        }
    }

    private var imagePlaceholder: some View {
        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
            .fill(JazTheme.surface)
            .frame(maxWidth: .infinity, minHeight: 154, maxHeight: 154)
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.jazSystem(20, weight: .medium))
                    Text("Loading image")
                        .font(JazFont.ui(12, weight: .medium))
                }
                .foregroundStyle(JazTheme.ink3)
            }
            .overlay(imageOutline)
    }

    @ViewBuilder
    private var fallbackRow: some View {
        if let fileReference {
            Button {
                onOpenFileReference(fileReference)
            } label: {
                fallbackContent(title: "Open image reference", detail: fileReference.display, icon: "doc.text.magnifyingglass")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Open \(fileReference.display)")
        } else if let previewURL {
            Button {
                onOpenWebURL(previewURL)
            } label: {
                fallbackContent(title: "Open image", detail: previewURL.absoluteString, icon: "photo")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(accessibilityLabel)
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

/// A chat table as the desktop draws it: rows on a card, no column lines, a
/// heavier rule closing the header and hairlines between rows. Columns size
/// like a browser's automatic table layout, so narrow columns stay narrow,
/// long text wraps, and only a table whose words cannot fit scrolls sideways.
