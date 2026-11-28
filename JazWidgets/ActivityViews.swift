import SwiftUI
import UIKit
import WidgetKit

// The parts both Jaz Live Activities are built from, so the Dynamic Island
// and the Lock Screen read the same way for a dictation and a voice call: a
// face, a muted status over a bold name, and round controls.

/// Who the activity is about: the bot's face as the app drew it, or a glyph.
struct ActivityFace: View {
    var avatar: String?
    var glyph: String
    var size: CGFloat

    var body: some View {
        if let avatar,
           let file = ActivityAvatar.file(avatar),
           let image = UIImage(contentsOfFile: file.path) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: glyph)
                .font(.system(size: size * 0.44, weight: .semibold))
                .frame(width: size, height: size)
                .background(.white.opacity(0.16), in: Circle())
        }
    }
}

/// A muted status over the bold name, beside the face.
struct ActivityLines<Status: View>: View {
    var name: String
    @ViewBuilder var status: Status

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            status
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
            Text(name)
                .font(.headline)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: ActivityMetrics.row, alignment: .leading)
    }
}

/// Counts up from a moment. A timer takes all the width it is offered, so it
/// is held to its digits.
struct ActivityTimer: View {
    var since: Date
    var alignment: Alignment = .leading

    var body: some View {
        Text("00:00")
            .hidden()
            .overlay(alignment: alignment) {
                Text(timerInterval: since...Date.distantFuture, countsDown: false)
                    .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            }
            .monospacedDigit()
    }
}

/// A round control at the activity's trailing edge.
struct ActivityRound: View {
    var symbol: String
    var fill: Color = .white.opacity(0.2)
    var ink: Color = .white

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(ink)
            .frame(width: ActivityMetrics.row, height: ActivityMetrics.row)
            .background(fill, in: Circle())
    }
}

enum ActivityMetrics {
    /// The height of an activity's one row: its face and its controls.
    static let row: CGFloat = 44
    static let compactFace: CGFloat = 24
    /// The width the lines take in the expanded island: what the narrowest
    /// island has left beside the face and two controls.
    static let islandLines: CGFloat = 160
    /// How far the expanded island's row drops, so a status as long as the
    /// name runs under the camera housing instead of behind it.
    static let islandDrop: CGFloat = 12
}

/// The expanded island: the card's row. iOS offers the leading side only the
/// width beside the camera housing, so the face and lines take their own.
@DynamicIslandExpandedContentBuilder
func activityIsland(
    face: some View,
    lines: some View,
    trailing: some View
) -> DynamicIslandExpandedContent<some View> {
    DynamicIslandExpandedRegion(.leading) {
        HStack(spacing: 12) {
            face
            lines
                .frame(width: ActivityMetrics.islandLines)
        }
        .fixedSize()
        .padding(.top, ActivityMetrics.islandDrop)
    }
    DynamicIslandExpandedRegion(.trailing) {
        trailing
            .padding(.top, ActivityMetrics.islandDrop)
    }
}

extension View {
    /// The Lock Screen and banner card: one row with room to its edges.
    func activityCard() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, 16)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
            .foregroundStyle(.white)
    }
}
