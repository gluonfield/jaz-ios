import SwiftUI
import UIKit

/// One file attached to a user message, from a saved block or a live upload.
nonisolated struct MessageAttachmentItem: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var mimeType: String?
    var size: Int?
    var uri: String?
    var serverPath: String?
    var uploading = false

    var isImage: Bool {
        TranscriptImageKind.isImage(name: name, mimeType: mimeType)
    }

    var detail: String {
        uploading ? "Uploading" : size.map(formatSize) ?? ""
    }

    init(block: MessageBlock) {
        id = block.id ?? [block.type, block.name, block.uri].compactMap { $0 }.joined(separator: ":")
        name = block.name ?? block.id ?? "attachment"
        mimeType = block.mimeType
        size = block.size
        uri = block.uri
        serverPath = block.serverPath
    }

    init(live: LiveAttachment) {
        id = live.id
        name = live.name
        mimeType = live.mimeType
        size = live.size
        uri = live.uri
        serverPath = live.serverPath
        uploading = live.uploading
    }
}

/// Mirrors the desktop `Bubble`: attachments stack above a right-aligned
/// `rounded-card` text bubble, with a leading gutter so it never fills the row.
struct UserMessageView: View, Equatable {
    var text: String
    var attachments: [MessageAttachmentItem]
    var projectedImages: [ProjectedImage] = []
    var sessionID: String?
    var findHighlight: TextFindHighlight?
    var look = MessageBubbleLook.prompt
    var address = MessageAddress()
    var reply: MessageReply?
    /// Where the message stands on its way to the server; nil once stored.
    var delivery: SentMessageDelivery?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var onOpenWebURL: (URL) -> Void = { _ in }

    /// Compared by what it draws, as Markdown is, so a transcript redrawn
    /// for a streamed chunk leaves its earlier prompts alone.
    static func == (lhs: UserMessageView, rhs: UserMessageView) -> Bool {
        lhs.text == rhs.text &&
            lhs.attachments == rhs.attachments &&
            lhs.projectedImages == rhs.projectedImages &&
            lhs.sessionID == rhs.sessionID &&
            lhs.findHighlight == rhs.findHighlight &&
            lhs.look == rhs.look &&
            lhs.address == rhs.address &&
            lhs.reply == rhs.reply &&
            lhs.delivery == rhs.delivery
    }

    /// The text bubble is all there is, so it lifts as itself.
    private var bubbleOnly: Bool {
        if case .failed = delivery?.state { return false }
        return attachments.isEmpty && projectedImages.isEmpty
    }

    var body: some View {
        let attachmentFindHighlight = findHighlight?.offset(
            by: TextFindHighlighter.occurrenceCount(in: text, highlight: findHighlight)
        )
        MessageRow(edge: .trailing, widthLimit: look.widthLimit(in:)) {
            VStack(alignment: .trailing, spacing: 6) {
                if !attachments.isEmpty {
                    MessageAttachmentsView(
                        attachments: attachments,
                        sessionID: sessionID,
                        findHighlight: attachmentFindHighlight,
                        onOpenFileReference: onOpenFileReference,
                        onOpenWebURL: onOpenWebURL
                    )
                }
                if !projectedImages.isEmpty {
                    ProjectedImagesView(
                        images: projectedImages,
                        sessionID: sessionID,
                        alignment: .trailing
                    )
                }
                if text.contains(where: { !$0.isWhitespace }) {
                    Group {
                        if text.utf8.count > TranscriptTextBudget.inlineBytes {
                            LongMessagePreview(excerpt: MessageReply.excerpt(text)) {
                                MessageSelectionSheet(text: text)
                            }
                        } else {
                            SelectableText(text: MentionText.attributed(text, fontSize: 16, findHighlight: findHighlight))
                        }
                    }
                    .messageBubble(look)
                    .environment(\.messageText, text)
                }
                if let delivery, case let .failed(reason) = delivery.state {
                    SentMessageFailure(sendID: delivery.id, reason: reason)
                }
            }
            .messageInteractions(
                MessageInteractionTarget(address: address, role: .user, text: text), quote: reply,
                lift: bubbleOnly ? .bubble(look) : .page
            )
            // The mark sits in the room beside the message, so its coming
            // and going moves nothing.
            .overlay(alignment: .bottomLeading) {
                if delivery?.state == .sending {
                    // Hung from the message's corner, level with its last line.
                    Color.clear
                        .frame(width: 0, height: 0)
                        .overlay(alignment: .bottomTrailing) {
                            SendingMark()
                                .fixedSize()
                                .padding(.trailing, 6)
                                .padding(.bottom, 13)
                        }
                }
            }
            .animation(.easeOut(duration: 0.2), value: delivery?.state)
        }
    }
}

private struct MessageAttachmentsView: View {
    var attachments: [MessageAttachmentItem]
    var sessionID: String?
    var findHighlight: TextFindHighlight?
    var onOpenFileReference: (FileReference) -> Void
    var onOpenWebURL: (URL) -> Void

    @State private var viewerSelection: ImageViewerSelection?

    var body: some View {
        let entries = findEntries
        let images = entries.filter { $0.item.isImage && sessionID != nil }
        let files = entries.filter { !($0.item.isImage && sessionID != nil) }
        VStack(alignment: .trailing, spacing: 6) {
            if !images.isEmpty, let sessionID {
                let side: CGFloat = images.count == 1 ? 180 : 104
                FlowLayout(spacing: 6, horizontalAlignment: .trailing) {
                    ForEach(images, id: \.item.id) { entry in
                        Button {
                            viewerSelection = ImageViewerSelection(id: entry.item.id)
                        } label: {
                            TranscriptImageTile(
                                source: .attachment(sessionID: sessionID, attachmentID: entry.item.id),
                                side: side
                            )
                                .overlay {
                                    if entry.matchesFind {
                                        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                                            .strokeBorder(JazTheme.primary, lineWidth: 2)
                                    }
                                }
                                .opacity(entry.item.uploading ? 0.55 : 1)
                                .overlay {
                                    if entry.item.uploading {
                                        SentUploadProgress(uploadID: entry.item.id)
                                    }
                                }
                        }
                        .buttonStyle(PressableButtonStyle())
                        .accessibilityLabel("Image, \(entry.item.name)")
                        .accessibilityHint("Opens the image")
                    }
                }
                .fullScreenCover(item: $viewerSelection) { selection in
                    TranscriptImageViewer(
                        images: images.map {
                            TranscriptViewerImage(
                                source: .attachment(sessionID: sessionID, attachmentID: $0.item.id),
                                name: $0.item.name,
                                size: $0.item.size
                            )
                        },
                        selection: TranscriptImageSource.attachment(sessionID: sessionID, attachmentID: selection.id).key
                    )
                }
            }
            if !files.isEmpty {
                FlowLayout(spacing: 6, horizontalAlignment: .trailing) {
                    ForEach(files, id: \.item.id) { entry in
                        AttachmentActionChip(
                            name: entry.item.name,
                            detail: entry.item.detail,
                            uri: entry.item.uri,
                            serverPath: entry.item.serverPath,
                            uploadID: entry.item.uploading ? entry.item.id : nil,
                            findHighlight: entry.findHighlight,
                            onOpenFileReference: onOpenFileReference,
                            onOpenWebURL: onOpenWebURL
                        )
                    }
                }
            }
        }
    }

    /// Find counts attachment names and sizes in message order, including
    /// images whose names are drawn only as an outline highlight.
    private var findEntries: [AttachmentFindEntry] {
        var offset = 0
        return attachments.map { item in
            let highlight = findHighlight?.offset(by: offset)
            let matches = TextFindHighlighter.occurrenceCount(in: item.name, highlight: findHighlight) +
                TextFindHighlighter.occurrenceCount(in: item.detail, highlight: findHighlight)
            offset += matches
            return AttachmentFindEntry(item: item, findHighlight: highlight, matchesFind: matches > 0)
        }
    }
}

private struct AttachmentFindEntry {
    var item: MessageAttachmentItem
    var findHighlight: TextFindHighlight?
    var matchesFind: Bool
}

private struct ImageViewerSelection: Identifiable {
    var id: String
}

/// Renders projected multimodal images (inline base64, web URLs, or session files)
/// from Cloud/Local messages and `acp_image` events with tap-to-zoom parity.
struct ProjectedImagesView: View {
    var images: [ProjectedImage]
    var sessionID: String?
    var alignment: FlowLayoutHorizontalAlignment = .leading

    @State private var viewerSelection: ImageViewerSelection?

    private var resolved: [(source: TranscriptImageSource, name: String)] {
        images.compactMap { image in
            guard let source = image.transcriptImageSource(sessionID: sessionID) else { return nil }
            return (source, image.displayName)
        }
    }

    var body: some View {
        let items = resolved
        if !items.isEmpty {
            let side: CGFloat = items.count == 1 ? 200 : 112
            FlowLayout(spacing: 6, horizontalAlignment: alignment) {
                ForEach(items, id: \.source.key) { item in
                    Button {
                        viewerSelection = ImageViewerSelection(id: item.source.key)
                    } label: {
                        TranscriptImageTile(source: item.source, side: side)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel("Image, \(item.name)")
                    .accessibilityHint("Opens the image")
                }
            }
            .fullScreenCover(item: $viewerSelection) { selection in
                TranscriptImageViewer(
                    images: items.map {
                        TranscriptViewerImage(source: $0.source, name: $0.name, size: nil)
                    },
                    selection: selection.id
                )
            }
        }
    }
}

/// Renders web/source citations attached to projected assistant replies.
struct ProjectedCitationsView: View {
    var citations: [ProjectedCitation]
    var onOpenWebURL: (URL) -> Void

    private var linkable: [(label: String, url: URL)] {
        var seen: Set<String> = []
        return citations.compactMap { citation in
            guard let url = citation.webURL, seen.insert(url.absoluteString).inserted else { return nil }
            return (citation.displayLabel, url)
        }
    }

    var body: some View {
        let items = linkable
        if !items.isEmpty {
            FlowLayout(spacing: 6, horizontalAlignment: .leading) {
                ForEach(items, id: \.url.absoluteString) { item in
                    Button {
                        onOpenWebURL(item.url)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "link")
                                .font(.jazSystem(10, weight: .semibold))
                                .foregroundStyle(JazTheme.ink3)
                            Text(item.label)
                                .font(JazFont.ui(11, weight: .medium))
                                .foregroundStyle(JazTheme.ink2)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .background(Capsule().fill(JazTheme.surface))
                        .overlay(Capsule().strokeBorder(JazTheme.borderDim, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Source: \(item.label)")
                }
            }
        }
    }
}

/// Full-screen, zoomable pager over one message's images.
struct TranscriptImageViewer: View {
    var images: [TranscriptViewerImage]
    @State var selection: String
    var store: TranscriptImageStore = .shared

    @Environment(\.dismiss) private var dismiss
    @State private var loaded: [String: UIImage] = [:]
    @State private var dragOffset: CGFloat = 0
    @State private var zoomed = false

    var body: some View {
        let current = images.first { $0.id == selection }
        ZStack {
            Color.black
                .opacity(1 - min(0.6, Double(abs(dragOffset)) / 600))
                .ignoresSafeArea()

            TabView(selection: $selection) {
                ForEach(images) { item in
                    ZoomableTranscriptImage(
                        source: item.source,
                        selected: item.id == selection,
                        store: store,
                        onLoad: { loaded[item.id] = $0 },
                        onZoomChange: { isZoomed in
                            if item.id == selection {
                                zoomed = isZoomed
                            }
                        }
                    )
                    .accessibilityLabel(item.name)
                    .tag(item.id)
                    .ignoresSafeArea()
                }
            }
            .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .automatic : .never))
            .onChange(of: selection) {
                // Pages left behind return to 1× (as in Photos), so only the
                // visible page can hold zoom.
                zoomed = false
            }
            .offset(y: dragOffset)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        guard !zoomed, abs(value.translation.height) > abs(value.translation.width) else {
                            return
                        }
                        dragOffset = value.translation.height
                    }
                    .onEnded { value in
                        if !zoomed, abs(dragOffset) > 140 {
                            dismiss()
                        } else {
                            withAnimation(.spring(duration: 0.25)) {
                                dragOffset = 0
                            }
                        }
                    }
            )
        }
        .overlay(alignment: .top) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.jazSystem(16, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
                Spacer(minLength: 0)
                if let current, let image = loaded[current.id] {
                    ShareLink(
                        item: Image(uiImage: image),
                        preview: SharePreview(current.name, image: Image(uiImage: image))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.jazSystem(16, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Share image")
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .opacity(dragOffset == 0 ? 1 : 0)
        }
        .overlay(alignment: .bottom) {
            if let current {
                Text([current.name, current.size.map(formatSize)].compactMap { $0 }.joined(separator: " · "))
                    .font(JazFont.ui(12))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 24)
                    .padding(.bottom, images.count > 1 ? 36 : 12)
                    .opacity(dragOffset == 0 ? 1 : 0)
            }
        }
        .statusBarHidden()
        .preferredColorScheme(.dark)
    }
}

private struct ZoomableTranscriptImage: View {
    @Environment(ConnectionStore.self) private var connection

    var source: TranscriptImageSource
    var selected: Bool
    var store: TranscriptImageStore
    var onLoad: (UIImage) -> Void
    var onZoomChange: (Bool) -> Void

    @State private var image: UIImage?
    @State private var loadedSource: TranscriptImageSource?
    @State private var failed = false
    @State private var retryAttempt = 0

    private var previewImage: UIImage? {
        store.cachedImage(for: source, tier: .full)
            ?? store.cachedImage(for: source, tier: .inline)
            ?? store.cachedImage(for: source, tier: .thumbnail)
    }

    private struct ViewerLoadKey: Hashable {
        var source: TranscriptImageSource
        var retryAttempt: Int
    }

    var body: some View {
        ZStack {
            if let image, loadedSource == source {
                ZoomableImageScrollView(image: image, selected: selected, onZoomChange: onZoomChange)
            } else if failed {
                Button {
                    store.invalidateCached(source: source)
                    image = nil
                    loadedSource = nil
                    failed = false
                    retryAttempt += 1
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.jazSystem(24, weight: .medium))
                        Text("Couldn't load image")
                            .font(JazFont.ui(14, weight: .medium))
                        Label("Tap to retry", systemImage: "arrow.clockwise")
                            .font(JazFont.ui(12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Couldn't load image")
                .accessibilityHint("Retries loading the image")
            } else if let preview = previewImage {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .overlay(alignment: .bottomTrailing) {
                        ProgressView()
                            .tint(.white.opacity(0.8))
                            .padding(16)
                    }
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: ViewerLoadKey(source: source, retryAttempt: retryAttempt)) {
            if loadedSource != source {
                image = nil
                failed = false
            }
            if let cached = store.cachedImage(for: source, tier: .full) {
                image = cached
                loadedSource = source
                failed = false
                onLoad(cached)
                return
            }
            let loaded = await store.image(
                for: source,
                tier: .full,
                repository: connection.repository
            )
            guard !Task.isCancelled else {
                return
            }
            if let loaded {
                image = loaded
                loadedSource = source
                failed = false
                onLoad(loaded)
            } else {
                image = nil
                loadedSource = nil
                failed = true
            }
        }
    }
}

/// UIKit scroll view zoom: pinch, pan, bounce and double-tap to zoom.
struct ZoomableImageScrollView: UIViewRepresentable {
    var image: UIImage
    var selected: Bool
    var onZoomChange: (Bool) -> Void

    func makeUIView(context: Context) -> ZoomingImageView {
        ZoomingImageView(image: image)
    }

    func updateUIView(_ view: ZoomingImageView, context: Context) {
        view.onZoomChange = onZoomChange
        view.setImage(image)
        if !selected, view.zoomScale != view.minimumZoomScale {
            view.setZoomScale(view.minimumZoomScale, animated: false)
        }
    }
}

final class ZoomingImageView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var reportedZoomed = false
    var onZoomChange: (Bool) -> Void = { _ in }

    init(image: UIImage) {
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 4
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        imageView.image = image
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func setImage(_ image: UIImage) {
        guard imageView.image !== image else {
            return
        }
        imageView.image = image
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image,
              image.size.width > 0, image.size.height > 0,
              bounds.width > 0, bounds.height > 0
        else { return }
        if zoomScale == minimumZoomScale {
            let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
            let fitted = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            imageView.frame = CGRect(origin: .zero, size: fitted)
            contentSize = fitted
            centerImage()
            // Setting insets does not move the offset; rest on the centred origin.
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        } else {
            centerImage()
        }
    }

    /// Keeps the photo centred at every zoom level so panning never reveals
    /// letterbox space.
    private func centerImage() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2)
        let vertical = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
        let zoomed = zoomScale > minimumZoomScale + 0.01
        guard zoomed != reportedZoomed else {
            return
        }
        reportedZoomed = zoomed
        onZoomChange(zoomed)
    }

    @objc private func toggleZoom(_ recognizer: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let point = recognizer.location(in: imageView)
        let scale = min(maximumZoomScale, 2.5)
        let size = CGSize(width: imageView.bounds.width / scale, height: imageView.bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
