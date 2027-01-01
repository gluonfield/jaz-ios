import SwiftUI

/// One app in the library: its preview, its name and one quiet line of
/// detail, as desktop's `AppCard` draws it.
struct AppLibraryCard: View {
    let app: PublishedApp
    var isSelected = false

    private static let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppPreview(kind: app.appKind, source: app.contentSource)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title)
                        .font(JazFont.ui(14, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                    Text(detail)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if !app.isPersonal {
                    Image(systemName: "person.2")
                        .font(.jazSystem(12, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .overlay(alignment: .top) {
                JazTheme.borderDim.frame(height: 0.5)
            }
        }
        .background(JazTheme.surface.opacity(0.6))
        .clipShape(Self.shape)
        .overlay {
            Self.shape.strokeBorder(
                isSelected ? JazTheme.ink.opacity(0.55) : JazTheme.border,
                lineWidth: isSelected ? 1 : 0.5
            )
        }
        .contentShape(Self.shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.title)
        .accessibilityValue(accessibilityDetail)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var detail: String {
        var parts = [app.appKind.label]
        // An app someone else shared says whose it is; the person's own says how fresh.
        if !app.isOwn, let owner = app.ownerDisplayName?.trimmed.nilIfEmpty {
            parts.append(owner)
        } else if let updated = RelativeTime.string(from: app.updatedAt).nilIfEmpty {
            parts.append(updated)
        }
        return parts.joined(separator: " · ")
    }

    private var accessibilityDetail: String {
        app.isPersonal ? detail : "\(detail), \(app.visibilityLabel.lowercased())"
    }
}

/// The top of a card: a sheet of the app's content rising from a tinted
/// field. A document shows its opening lines and a page a picture of itself;
/// neither can be touched, and a page's `window.jaz` is never answered.
struct AppPreview: View {
    let kind: AppKind
    let source: AppContentSource?
    var widget: ArtifactEvent?

    @Environment(AppLibraryStore.self) private var library
    @Environment(\.colorScheme) private var colorScheme

    @State private var page: UIImage?

    private static let sheet = UnevenRoundedRectangle(topLeadingRadius: 9, topTrailingRadius: 9, style: .continuous)

    private var content: AppContent? {
        if let widget { return .html(widget.widgetCode) }
        guard let source, case let .loaded(content) = library.contents[source] else { return nil }
        return content
    }

    private var pageKey: AppPagePreviewRenderer.Key? {
        guard let source, case .html = content else { return nil }
        return .init(source: source, colorScheme: colorScheme)
    }

    var body: some View {
        Color.clear
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .overlay(alignment: .bottom) {
                GeometryReader { field in
                    let width = field.size.width * 0.82
                    sheetContent(width: width)
                        .frame(width: width, height: field.size.height * 0.88, alignment: .top)
                        .background(JazTheme.bg)
                        .clipShape(Self.sheet)
                        .overlay {
                            Self.sheet.strokeBorder(JazTheme.ink.opacity(0.08), lineWidth: 0.5)
                        }
                        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .background(JazTheme.ink.opacity(0.05))
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: source) {
                guard widget == nil, let source else { return }
                await library.loadContent(source)
            }
            .task(id: pageKey) {
                guard let pageKey, case let .html(code) = content else {
                    page = nil
                    return
                }
                page = AppPagePreviewRenderer.shared.cached(pageKey)
                if page == nil {
                    let drawn = await AppPagePreviewRenderer.shared.preview(of: code, key: pageKey)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.25)) {
                        page = drawn
                    }
                }
            }
    }

    @ViewBuilder
    private func sheetContent(width: CGFloat) -> some View {
        if kind == .board {
            BoardSketch()
                .padding(width * 0.07)
        } else if case let .markdown(text) = content {
            // Laid out a phone wide, then scaled down to the sheet.
            let scale = width / Self.documentWidth
            MarkdownText(text: String(text.prefix(1_200)), fontSize: 15)
                .environment(\.markdownArtifactMode, .preview)
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .frame(width: Self.documentWidth, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: width, alignment: .topLeading)
                .transition(.opacity)
        } else if let page {
            Image(uiImage: page)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: width, alignment: .top)
                .transition(.opacity)
        } else {
            Image(systemName: kind == .document ? "doc.text" : "macwindow")
                .font(.jazSystem(20, weight: .regular))
                .foregroundStyle(JazTheme.ink3.opacity(0.55))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private static let documentWidth: CGFloat = 340
}

/// A board's preview: tiles on its grid, the same for every board.
private struct BoardSketch: View {
    var body: some View {
        GeometryReader { proxy in
            let gap = proxy.size.width * 0.045
            let column = (proxy.size.width - gap * 2) / 3
            let row = column * 0.62
            VStack(alignment: .leading, spacing: gap) {
                HStack(spacing: gap) {
                    tile(width: column * 2 + gap, height: row)
                    tile(width: column, height: row)
                }
                HStack(spacing: gap) {
                    tile(width: column, height: row)
                    tile(width: column, height: row)
                    tile(width: column, height: row)
                }
                tile(width: proxy.size.width, height: row)
            }
        }
    }

    private func tile(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(JazTheme.surface2.opacity(0.75))
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
            }
            .frame(width: width, height: height)
    }
}

/// The library while it loads: cards with nothing on them yet.
struct AppLibraryCardSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            JazTheme.surface2.opacity(0.6)
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
            VStack(alignment: .leading, spacing: 7) {
                Capsule().fill(JazTheme.surface2).frame(width: 96, height: 10)
                Capsule().fill(JazTheme.surface2.opacity(0.7)).frame(width: 58, height: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(JazTheme.surface.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
