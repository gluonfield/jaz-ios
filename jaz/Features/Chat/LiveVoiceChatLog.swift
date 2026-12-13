import SwiftUI

struct LiveVoiceChatLine: Identifiable, Equatable {
    var id: String
    var isUser: Bool
    var text: String

    /// The chat as it stood when the call began; the call's own turns follow it.
    static func threadHistory(messages: [ChatMessage]) -> [LiveVoiceChatLine] {
        messages.compactMap { message in
            guard message.role == "user" || message.role == "assistant", !message.displayText.trimmed.isEmpty else { return nil }
            return LiveVoiceChatLine(id: "\(message.seq)", isUser: message.role == "user", text: message.displayText)
        }
    }

    /// The chat so far, with every turn of the call in its normal place.
    static func conversation(history: [LiveVoiceChatLine], messages: [LiveVoiceMessage]) -> [LiveVoiceChatLine] {
        history + messages.map { LiveVoiceChatLine(id: $0.id, isUser: $0.isFromUser, text: $0.text) }
    }

    /// The visible conversation, including spoken turns from previous calls.
    static func botHistory(messages: [ChatMessage], events: [SessionEvent]) -> [LiveVoiceChatLine] {
        BotChatBuilder.build(messages: messages, events: events).entries.compactMap { entry in
            switch entry.content {
            case let .user(text, _):
                LiveVoiceChatLine(id: entry.id, isUser: true, text: text)
            case let .bot(_, _, text):
                LiveVoiceChatLine(id: entry.id, isUser: false, text: text)
            case .activity, .question, .presented, .app, .mcpApp:
                nil
            }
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
                        UserMessageView(text: line.text, attachments: [])
                    } else {
                        BoundedMarkdownText(text: line.text)
                            .environment(\.messageText, line.text)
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
