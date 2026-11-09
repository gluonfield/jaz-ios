import SwiftUI

struct LiveVoiceCaptions: View {
    let messages: [LiveVoiceMessage]
    let finalized: Set<String>
    let assistantName: String
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var following = true
    @State private var atBottom = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if messages.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Your words will appear here")
                            .font(.title3.weight(.medium))
                        Text("Speak naturally. The transcript appears as your words are recognized.")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.vertical, 28)
                    .accessibilityIdentifier("voice-transcript-empty")
                }
                ForEach(messages) { message in
                    caption(message)
                }
                Color.clear.frame(height: 1).id("voice-transcript-bottom")
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 36
        } action: { _, nearBottom in
            atBottom = nearBottom
        }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { following = false }
            if phase == .idle { following = atBottom }
        }
        .onChange(of: messages) { _, _ in
            if following { position.scrollTo(edge: .bottom) }
        }
        .overlay(alignment: .bottom) {
            if !following && !atBottom {
                Button {
                    following = true
                    position.scrollTo(edge: .bottom)
                } label: {
                    Label("Latest", systemImage: "arrow.down")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Color(white: 0.18), in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.bottom, 8)
                .accessibilityIdentifier("voice-transcript-latest")
            }
        }
        .accessibilityIdentifier("voice-transcript-scroll")
    }

    private func caption(_ message: LiveVoiceMessage) -> some View {
        let user = message.role == "user"
        let live = !finalized.contains(message.id) && message.id == messages.last?.id
        return HStack {
            if user { Spacer(minLength: 24) }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(user ? "You" : assistantName)
                        .font(.caption.weight(.semibold))
                    if live {
                        Text("Live transcript")
                            .font(.caption)
                    } else if user && finalized.contains(message.id) {
                        Label("Recognized", systemImage: "checkmark")
                            .font(.caption)
                    }
                }
                .foregroundStyle(user ? Color(red: 0.56, green: 0.86, blue: 0.77) : .white.opacity(0.55))
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.95))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(user ? "voice-user-caption" : "voice-response-caption")
            }
            .padding(user ? 16 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if user { RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.075, green: 0.14, blue: 0.13)) }
            }
            if !user { Spacer(minLength: 12) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct LiveVoiceMicrophoneStatus: View {
    let phase: LiveVoiceSession.Phase
    let muted: Bool
    let inputActive: Bool
    let inputLevel: Double
    let recognizing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var title: String {
        switch phase {
        case .off: "Voice ended"
        case .connecting: "Connecting…"
        case .ending: "Ending conversation…"
        case .error: "Voice disconnected"
        case .listening:
            muted ? "Microphone off" : inputActive ? "Hearing you" : recognizing ? "Recognizing your words…" : "Listening"
        }
    }

    private var enabled: Bool { phase == .listening && !muted }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(enabled ? Color(red: 0.56, green: 0.86, blue: 0.77) : .white.opacity(0.5))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.medium))
                if phase == .listening {
                    Text(muted ? "Tap the microphone to speak" : "Microphone on · Speak anytime")
                        .font(.caption).foregroundStyle(.white.opacity(0.55))
                }
            }
            Spacer(minLength: 4)
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<7) { index in
                    Capsule()
                        .fill(enabled ? Color(red: 0.56, green: 0.86, blue: 0.77) : .white.opacity(0.25))
                        .frame(width: 3, height: 4 + (enabled ? inputLevel : 0) * Double(28 - abs(3 - index) * 5))
                }
            }
            .frame(width: 42, height: 32)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: inputLevel)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("voice-microphone-status")
    }
}
