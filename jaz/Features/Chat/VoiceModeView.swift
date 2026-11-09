import SwiftUI
import UIKit

extension View {
    /// Voice mode over a chat. Turns go on while the chat is covered, so
    /// closing it reloads the thread and listens from where it now ends.
    func voiceMode(isPresented: Binding<Bool>, sessionID: String, bot: Bot? = nil) -> some View {
        modifier(VoiceModeCover(isPresented: isPresented, sessionID: sessionID, bot: bot))
    }
}

private struct VoiceModeCover: ViewModifier {
    @Binding var isPresented: Bool
    let sessionID: String
    let bot: Bot?

    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented, onDismiss: reload) {
            VoiceModeView(sessionID: sessionID, bot: bot) {
                isPresented = false
            }
        }
    }

    private func reload() {
        Task {
            await sessionStore.loadThread(id: sessionID)
            streams.subscribeEvents(for: sessionID, afterSeq: sessionStore.details[sessionID]?.resumeSeq)
        }
    }
}

struct VoiceModeView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessions
    @Environment(SystemIntegrationStore.self) private var system
    @State private var voice: LiveVoiceSession?
    @State private var history: [LiveVoiceChatLine] = []
    @State private var setupError = ""
    @State private var closing = false

    var sessionID: String
    /// The bot the conversation is with, when the thread is a bot's.
    var bot: Bot?
    var onExit: () -> Void

    var body: some View {
        Group {
            if let voice {
                LiveVoiceScreen(voice: voice, bot: bot, history: history, onExit: close)
            } else {
                ContentUnavailableView {
                    Label("Voice unavailable", systemImage: "waveform")
                } description: {
                    Text(setupError)
                } actions: {
                    Button("Return to chat", action: onExit)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            guard voice == nil else { return }
            guard let repository = connection.repository as? RemoteSessionRepository else {
                setupError = APIError.missingRepository.localizedDescription
                return
            }
            let session = repository.makeLiveVoiceSession(sessionID: sessionID)
            let conversation = sessions.details[sessionID]?.session
            session.activity.title = bot?.name ?? conversation?.title ?? conversation?.slug ?? "Jaz"
            session.activity.kind = bot == nil ? "chat" : "bot"
            session.activity.installationID = system.currentInstallationID
            let detail = sessions.details[sessionID]
            history = bot == nil
                ? LiveVoiceChatLine.threadHistory(messages: detail?.messages ?? [])
                : LiveVoiceChatLine.botHistory(messages: detail?.messages ?? [], events: detail?.events ?? [])
            voice = session
            session.start()
        }
        .onChange(of: voice?.phase) { _, phase in
            if closing && (phase == .off || phase == .error) {
                onExit()
            }
        }
        .onDisappear {
            voice?.dispose()
        }
    }

    private func close() {
        closing = true
        guard let voice, voice.phase != .off, voice.phase != .error else {
            onExit()
            return
        }
        voice.end()
    }
}

struct LiveVoiceScreen: View {
    @Bindable var voice: LiveVoiceSession
    /// A bot speaks with its own face; anything else with Jaz's.
    var bot: Bot?
    var history: [LiveVoiceChatLine] = []
    var onExit: () -> Void

    @State private var chatShown = false
    @State private var avatarPull: CGFloat = 0
    @Namespace private var avatarSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settingsPresented = false
    @State private var draft = ""
    @State private var sendingText = false
    @FocusState private var textFocused: Bool
    @ScaledMetric(relativeTo: .body) private var responseTextSize = 18

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ZStack {
                    Color.black.ignoresSafeArea()
                    LiveVoiceTransportView(session: voice)
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                    if chatShown {
                        chatLayout
                    } else if geometry.size.height < 360 {
                        HStack(spacing: 24) {
                            if geometry.size.height > 160 {
                                pullableCharacter(size: min(geometry.size.height * 0.7, 180) * 0.8)
                            }
                            statusPanel
                                .frame(maxWidth: 360)
                        }
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(spacing: 24) {
                            Spacer(minLength: 8)
                            pullableCharacter(size: min(geometry.size.width * 0.56, 320) * 0.8)
                            statusPanel
                                .frame(maxWidth: 360)
                                .frame(maxHeight: min(geometry.size.height * 0.32, 200))
                                .padding(.horizontal, 28)
                            Spacer(minLength: 8)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        settingsPresented = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 21, weight: .medium))
                    }
                    .accessibilityLabel("Voice settings")
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationTitle("")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) {
                    LiveVoiceCaptureWave(level: voice.microphoneLevel, phase: voice.phase, muted: voice.muted)
                        .frame(maxWidth: 240)
                        .frame(height: 30)
                    controls
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .background(.black)
            }
            .sheet(isPresented: $settingsPresented) {
                LiveVoiceSettingsView(voice: voice)
            }
        }
        .tint(.white)
    }

    /// The chat above, the live text between it and the composer.
    private var chatLayout: some View {
        VStack(spacing: 0) {
            LiveVoiceChatLog(lines: chatLines)
            HStack(spacing: 12) {
                pullableCharacter(size: 44)
                statusPanel
                    .frame(maxHeight: 96)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .transition(.opacity)
    }

    /// The response being spoken stays in the live text until the next one.
    private var chatLines: [LiveVoiceChatLine] {
        let spoken = captionedResponse?.id
        return history + voice.messages.filter { $0.id != spoken }.map {
            LiveVoiceChatLine(id: $0.id, isUser: $0.role == "user", text: $0.text)
        }
    }

    private var captionedResponse: LiveVoiceMessage? {
        guard status == nil,
              let response = voice.messages.last(where: { $0.role == "assistant" }),
              !response.text.trimmed.isEmpty
        else { return nil }
        return response
    }

    private func pullableCharacter(size: CGFloat) -> some View {
        character(size: size)
            .overlay(alignment: .top) {
                if !chatShown {
                    Capsule()
                        .fill(.white.opacity(0.25))
                        .frame(width: 36, height: 4)
                        .offset(y: -20)
                        .accessibilityHidden(true)
                }
            }
            .matchedGeometryEffect(id: "avatar", in: avatarSpace)
            .offset(y: avatarPull)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggleChat)
            .gesture(avatarDrag)
            .accessibilityAction(named: chatShown ? "Hide chat" : "Show chat", toggleChat)
    }

    private var avatarDrag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                let distance = value.translation.height
                avatarPull = (chatShown ? min(0, distance) : max(0, distance)) * 0.5
            }
            .onEnded { value in
                let distance = value.predictedEndTranslation.height
                let toggles = chatShown ? distance < -80 : distance > 120
                withAnimation(chatAnimation) {
                    avatarPull = 0
                    if toggles {
                        chatShown.toggle()
                    }
                }
            }
    }

    private var chatAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.32)
    }

    private func toggleChat() {
        withAnimation(chatAnimation) {
            chatShown.toggle()
        }
    }

    private var status: String? {
        switch voice.phase {
        case .off:
            "Voice ended"
        case .connecting:
            "Connecting…"
        case .listening:
            nil
        case .ending:
            "Ending conversation…"
        case .error:
            "Voice disconnected"
        }
    }

    @ViewBuilder
    private func character(size: CGFloat) -> some View {
        Group {
            if let bot {
                BotFace(
                    avatar: bot.avatar,
                    size: size * 0.72,
                    mood: voice.phase == .connecting || voice.working ? .working : .idle,
                    live: true
                )
                .scaleEffect(1 + 0.08 * min(1, voice.level))
                .animation(.easeOut(duration: 0.12), value: voice.level)
                .frame(width: size, height: size)
            } else {
                LiveVoiceCharacter(
                    level: voice.level,
                    phase: voice.phase,
                    muted: voice.muted,
                    working: voice.working
                )
                .frame(width: size, height: size)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(bot.map { "\($0.name) voice" } ?? "Jaz voice")
        .accessibilityValue(status ?? (voice.muted ? "Microphone muted" : voice.working ? "Working" : "Microphone on"))
    }

    private var statusPanel: some View {
        ScrollView {
            statusView
                .padding(.vertical, 12)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.top, for: .alignment)
        .accessibilityIdentifier("voice-response-scroll")
    }

    private var statusView: some View {
        VStack(alignment: chatShown ? .leading : .center, spacing: 12) {
            if let status {
                Text(status)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.5))
                    .liveShimmer(
                        active: voice.phase == .connecting || voice.phase == .ending,
                        color: .white.opacity(0.5)
                    )
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            } else if let response = captionedResponse {
                Text(response.text)
                    .font(.system(size: responseTextSize))
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(chatShown ? .leading : .center)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("voice-response-caption")
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if !voice.error.isEmpty {
                ScrollView {
                    Text(voice.error)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: 78)
            }
            if voice.phase == .error || voice.phase == .off {
                Button(voice.settings?.unavailableReason == nil ? "Reconnect" : "Voice settings") {
                    if voice.settings?.unavailableReason != nil {
                        settingsPresented = true
                    } else {
                        voice.start()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
            }
            if voice.error.localizedCaseInsensitiveContains("microphone") {
                Button("Open microphone settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                .font(.system(size: 13))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: chatShown ? .leading : .center)
    }

    private var controls: some View {
        HStack(alignment: .bottom, spacing: 10) {
            HStack(alignment: .bottom, spacing: 2) {
                Button {
                    textFocused = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .regular))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .disabled(voice.phase != .listening)
                .accessibilityLabel("Type a message")
                TextField("Ask \(bot?.name ?? "Jaz")", text: $draft, axis: .vertical)
                    .font(.system(size: 17))
                    .lineLimit(1...4)
                    .focused($textFocused)
                    .submitLabel(.send)
                    .onSubmit(sendText)
                    .padding(.vertical, 13)
                    .padding(.trailing, draft.trimmed.isEmpty ? 14 : 0)
                    .disabled(voice.phase != .listening)
                if !draft.trimmed.isEmpty {
                    Button(action: sendText) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 27))
                            .frame(width: 44, height: 48)
                    }
                    .disabled(voice.phase != .listening || sendingText)
                    .accessibilityLabel("Send message")
                }
            }
            .background(Color(white: 0.065), in: RoundedRectangle(cornerRadius: 27))
            .overlay {
                RoundedRectangle(cornerRadius: 27)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
            Button {
                voice.toggleMute()
            } label: {
                Image(systemName: voice.muted ? "mic.slash" : "mic")
                    .font(.system(size: 21, weight: .medium))
                    .frame(width: 50, height: 50)
                    .background(Color(white: voice.muted ? 0.16 : 0.065), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
            }
            .disabled(voice.phase != .listening)
            .accessibilityLabel(voice.muted ? "Unmute microphone" : "Mute microphone")
            .accessibilityValue(voice.muted ? "Muted" : "On")
            Button(action: onExit) {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.black)
                    .liveShimmer(active: voice.phase == .ending, color: .black)
                    .frame(width: 50, height: 50)
                    .background(.white, in: Circle())
            }
            .disabled(voice.phase == .ending)
            .accessibilityLabel("End voice conversation")
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(.white)
    }

    private func sendText() {
        let text = draft.trimmed
        guard !text.isEmpty, voice.phase == .listening, !sendingText else { return }
        sendingText = true
        Task {
            defer { sendingText = false }
            guard await voice.sendText(text) else { return }
            if draft.trimmed == text {
                draft = ""
                textFocused = false
            }
        }
    }
}
