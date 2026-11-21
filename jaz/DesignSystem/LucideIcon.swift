import SwiftUI

/// The Lucide glyphs desktop draws in its threads, vendored from the
/// lucide-react release desktop ships as template vectors (`Lucide-*` in the
/// asset catalog, licence in `Lucide-LICENSE.txt`). Each keeps Lucide's
/// 24-unit grid and 2-unit stroke, so it holds desktop's proportions at any
/// size.
enum LucideIcon: String, CaseIterable {
    case arrowDown = "arrow-down"
    case arrowUp = "arrow-up"
    case bot
    case check
    case chevronDown = "chevron-down"
    case chevronRight = "chevron-right"
    case circleAlert = "circle-alert"
    case circleEllipsis = "circle-ellipsis"
    case copy
    case filePenLine = "file-pen-line"
    case fileText = "file-text"
    case folderOpen = "folder-open"
    case globe
    case image
    case layoutDashboard = "layout-dashboard"
    case loaderCircle = "loader-circle"
    case paperclip
    case play
    case rotateCw = "rotate-cw"
    case scrollText = "scroll-text"
    case search
    case squareTerminal = "square-terminal"
    case x

    var assetName: String {
        "Lucide-\(rawValue)"
    }
}

/// A Lucide glyph `size` points square, drawn in the foreground style.
struct LucideGlyph: View {
    var icon: LucideIcon
    var size: CGFloat

    var body: some View {
        Image(icon.assetName)
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Desktop's running indicator: the loader circle turning once a second.
struct LucideSpinner: View {
    var size: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            LucideGlyph(icon: .loaderCircle, size: size)
                .rotationEffect(.degrees(turn * 360))
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Running")
    }
}
