import SwiftUI

extension EnvironmentValues {
    @Entry var sentMessageDeliveries = SentMessageDeliveries()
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

struct SentMessageFailure: View {
    var sessionID: String
    var target: SentMessageDelivery.Target
    var reason: String
    @State private var changing = false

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
                action("Retry", color: JazTheme.ink) { change(.retry) }
                action("Delete", color: JazTheme.ink3) { change(.discard) }
            }
            .disabled(changing)
            // The labels end on the message's edge; their touch targets reach past it.
            .padding(.trailing, -10)
        }
        .padding(.top, 2)
        .transition(.opacity)
    }

    private func change(_ action: OutboxAction) {
        switch target {
        case let .outbox(id):
            changing = true
            Task {
                await streams?.changeDelivery(action, sessionID: sessionID, requestID: id)
                changing = false
            }
        case let .device(id):
            if action == .retry {
                streams?.retry(sessionID: sessionID, sendID: id)
            } else {
                streams?.discard(sessionID: sessionID, sendID: id)
            }
        case let .groupPost(id):
            if action == .retry {
                Task { await bots?.retryPost(id, in: sessionID) }
            } else {
                bots?.discardPost(id, in: sessionID)
            }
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
