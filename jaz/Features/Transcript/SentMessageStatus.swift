import SwiftUI

/// The chat a sent message is drawn in, which is who sends it again or
/// deletes it. It is a plain value, equal from one drawing of the chat to
/// the next: closures here would differ every time, and an environment
/// value that changes makes every message under it check itself again,
/// once for each piece of a streaming reply.
enum SentMessageChat: Hashable {
    /// A thread, or the chat with one bot.
    case thread(String)
    /// A group, whose posts go to its room.
    case group(String)
}

extension EnvironmentValues {
    /// Each sent message still on its way or not sent, by the sequence the
    /// transcript draws it under.
    @Entry var sentMessageDeliveries: [Int: SentMessageDelivery] = [:]
    @Entry var sentMessageChat: SentMessageChat?
}

/// A message on its way: a small clock beside it. A send the server takes
/// at once never shows it, so only a slow one is marked.
struct SendingMark: View {
    @State private var shown = false

    var body: some View {
        Image(systemName: "clock")
            .font(.jazSystem(11, weight: .medium))
            .foregroundStyle(JazTheme.ink3)
            .opacity(shown ? 1 : 0)
            .accessibilityLabel("Sending")
            .accessibilityHidden(!shown)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    shown = true
                }
            }
    }
}

/// Under a message the server never took: that it was not sent, why, and
/// the two things to do about it.
struct SentMessageFailure: View {
    var sendID: UUID
    var reason: String

    @Environment(\.sentMessageChat) private var chat
    @Environment(StreamCoordinator.self) private var streams: StreamCoordinator?
    @Environment(BotStore.self) private var bots: BotStore?

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.jazSystem(12, weight: .medium))
                Text("Not sent")
                    .font(JazFont.ui(12, weight: .medium))
            }
            .foregroundStyle(JazTheme.danger)
            .accessibilityElement(children: .combine)

            if !reason.trimmed.isEmpty {
                Text(reason)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }

            HStack(spacing: 4) {
                action("Retry", color: JazTheme.ink, perform: retry)
                action("Delete", color: JazTheme.ink3, perform: discard)
            }
            // The labels end on the message's edge; their touch targets reach past it.
            .padding(.trailing, -10)
        }
        .padding(.top, 2)
        .transition(.opacity)
    }

    private func retry() {
        switch chat {
        case let .thread(sessionID):
            streams?.retry(sessionID: sessionID, sendID: sendID)
        case let .group(groupID):
            Task {
                await bots?.retryPost(sendID, in: groupID)
            }
        case nil:
            break
        }
    }

    private func discard() {
        switch chat {
        case let .thread(sessionID):
            streams?.discard(sessionID: sessionID, sendID: sendID)
        case let .group(groupID):
            bots?.discardPost(sendID, in: groupID)
        case nil:
            break
        }
    }

    private func action(_ title: String, color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}
