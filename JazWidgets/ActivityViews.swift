import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

// A live session in the Dynamic Island and on the Lock Screen. A dictation and
// a voice call read the same way: a face, a muted status over a bold name, and
// round controls. Each widget states only what differs.

/// Who a session is with, and where a tap on it goes.
struct ActivitySubject {
    var name: String
    /// The bot's face, as `ActivityAvatar` names it.
    var avatar: String?
    /// Drawn where there is no face.
    var glyph: String
    var url: URL?
    var isLoading: Bool = false
}

/// One row for the Lock Screen and the expanded island, and the face and a
/// state either side of the camera housing when the island is compact.
@MainActor
func sessionActivity<Attributes: ActivityAttributes, Status: View, Controls: View, Compact: View>(
    for attributes: Attributes.Type,
    subject: @escaping (ActivityViewContext<Attributes>) -> ActivitySubject,
    @ViewBuilder status: @escaping (ActivityViewContext<Attributes>) -> Status,
    @ViewBuilder controls: @escaping (ActivityViewContext<Attributes>) -> Controls,
    @ViewBuilder compact: @escaping (ActivityViewContext<Attributes>) -> Compact
) -> some WidgetConfiguration {
    ActivityConfiguration(for: attributes) { context in
        let subject = subject(context)
        HStack(spacing: 12) {
            ActivityFace(subject: subject, size: ActivityMetrics.row)
            ActivityLines(name: subject.name) {
                status(context)
            }
            ActivityControls {
                controls(context)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .activityBackgroundTint(.black)
        .activitySystemActionForegroundColor(.white)
        .foregroundStyle(.white)
        .widgetURL(subject.url)
    } dynamicIsland: { context in
        let subject = subject(context)
        return DynamicIsland {
            // iOS offers the leading side only the width beside the camera
            // housing, so the face and lines take their own.
            DynamicIslandExpandedRegion(.leading) {
                HStack(spacing: 12) {
                    ActivityFace(subject: subject, size: ActivityMetrics.row)
                    ActivityLines(name: subject.name) {
                        status(context)
                    }
                    .frame(width: ActivityMetrics.islandLines)
                }
                .fixedSize()
                .padding(.top, ActivityMetrics.islandDrop)
            }
            DynamicIslandExpandedRegion(.trailing) {
                ActivityControls {
                    controls(context)
                }
                .padding(.top, ActivityMetrics.islandDrop)
            }
        } compactLeading: {
            ActivityFace(subject: subject, size: ActivityMetrics.compactFace)
        } compactTrailing: {
            compact(context)
                .font(.body.weight(.semibold))
                .tint(.white)
        } minimal: {
            ActivityMinimalFace(subject: subject)
        }
        .keylineTint(.white)
        .widgetURL(subject.url)
    }
}

private enum ActivityMetrics {
    /// The height of the row: its face and its controls.
    static let row: CGFloat = 44
    static let compactFace: CGFloat = 24
    /// The width the lines take in the expanded island: what the narrowest
    /// island has left beside the face and two controls.
    static let islandLines: CGFloat = 160
    /// How far the expanded island's row drops, so a state as long as the
    /// name runs under the camera housing instead of behind it.
    static let islandDrop: CGFloat = 12
}

/// The bot's face as the app drew it, or the subject's glyph.
private struct ActivityFace: View {
    var subject: ActivitySubject
    var size: CGFloat

    var body: some View {
        if let avatar = subject.avatar,
           let file = ActivityAvatar.file(avatar),
           let image = UIImage(contentsOfFile: file.path) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: subject.glyph)
                .font(.system(size: size * 0.44, weight: .semibold))
                .frame(width: size, height: size)
                .background(.white.opacity(0.16), in: Circle())
        }
    }
}

/// The circular minimal Dynamic Island icon, overlaid with a live spinner
/// while the session is connecting or reconnecting.
private struct ActivityMinimalFace: View {
    var subject: ActivitySubject

    var body: some View {
        if subject.isLoading {
            ZStack {
                ActivityFace(subject: subject, size: ActivityMetrics.compactFace - 2)
                    .clipShape(Circle())
                    .opacity(0.45)
                Circle()
                    .stroke(.white.opacity(0.28), lineWidth: 1.5)
                ProgressView()
                    .tint(.white)
                    .controlSize(.small)
            }
            .frame(width: ActivityMetrics.compactFace, height: ActivityMetrics.compactFace)
            .accessibilityLabel("\(subject.name), connecting")
        } else {
            ActivityFace(subject: subject, size: ActivityMetrics.compactFace)
        }
    }
}

/// A muted status over the bold name, beside the face.
private struct ActivityLines<Status: View>: View {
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

/// The round controls at the row's trailing edge.
private struct ActivityControls<Controls: View>: View {
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(spacing: 10) {
            controls
        }
        .buttonStyle(.plain)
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

/// A round control's face.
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
