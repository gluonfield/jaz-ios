import SwiftUI

struct LiveVoiceChatLine: Identifiable, Equatable {
    var id: String
    var isUser: Bool
    var text: String

    /// The chat as it stood when the call began; the call's own turns follow it.
    /// A bot's thread shows only what people typed and what the bot sent.
    static func history(messages: [ChatMessage], events: [SessionEvent], isBot: Bool) -> [LiveVoiceChatLine] {
        if isBot {
            return BotChatBuilder.build(messages: messages, events: events).entries.compactMap { entry in
                switch entry.content {
                case let .user(text, _):
                    LiveVoiceChatLine(id: entry.id, isUser: true, text: text)
                case let .bot(_, _, text):
                    LiveVoiceChatLine(id: entry.id, isUser: false, text: text)
                case .activity, .question:
                    nil
                }
            }
        }
        return messages.compactMap { message in
            guard message.role == "user" || message.role == "assistant", !message.displayText.trimmed.isEmpty else { return nil }
            return LiveVoiceChatLine(id: "\(message.seq)", isUser: message.role == "user", text: message.displayText)
        }
    }
}

/// The chat revealed by pulling the avatar down during a voice call.
struct LiveVoiceChatLog: View {
    var lines: [LiveVoiceChatLine]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(lines) { line in
                    if line.isUser {
                        Text(line.text)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous))
                            .padding(.leading, userMessageLeadingGutter)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    } else {
                        BoundedMarkdownText(text: line.text)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .defaultScrollAnchor(.bottom)
        .accessibilityIdentifier("voice-chat-log")
    }
}
