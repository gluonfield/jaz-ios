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
                setupError = connection.isCloud
                    ? "Voice mode requires a local Jaz server."
                    : APIError.missingRepository.localizedDescription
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
    @State private var faceDrag: DragGesture.Value?
    // DragGesture.Value.time is not on the Date.now clock.
    @State private var faceMovedAt = Date.distantPast
    @GestureState private var faceHeld = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settingsPresented = false
    @State private var draft = ""
    @State private var sendingText = false
    @FocusState private var textFocused: Bool
    @ScaledMetric(relativeTo: .body) private var responseTextSize = 18

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                stageContent(LiveVoiceStage(bounds: geometry.size))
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
                    if chatShown {
                        statusContent
                    }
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

    /// The chat stays mounted beneath one face, so a drag only ever moves things.
    private func stageContent(_ stage: LiveVoiceStage) -> some View {
        let progress = stage.progress(chatShown: chatShown, drag: faceDrag?.translation.height ?? 0)
        return ZStack {
            Color.black.ignoresSafeArea()
            LiveVoiceTransportView(session: voice)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            LiveVoiceChatLog(lines: LiveVoiceChatLine.conversation(history: history, messages: voice.messages))
                .padding(.bottom, LiveVoiceStage.chatBandHeight)
                .opacity(stage.chatOpacity(at: progress))
                .allowsHitTesting(chatShown)
                .accessibilityHidden(!chatShown)
            statusPanel
                .frame(width: stage.panel.width, height: stage.panel.height)
                .position(x: stage.panel.midX, y: stage.panel.midY)
                .opacity(stage.liveTextOpacity(at: progress))
                .allowsHitTesting(!chatShown)
                .accessibilityHidden(chatShown)
            face(stage, progress: progress)
        }
    }

    private var captionedResponse: LiveVoiceMessage? {
        guard status == nil,
              let response = voice.messages.last(where: { $0.role == "assistant" }),
              !response.text.trimmed.isEmpty
        else { return nil }
        return response
    }

    private func face(_ stage: LiveVoiceStage, progress: CGFloat) -> some View {
        let size = stage.faceSize(at: progress)
        let center = stage.faceCenter(at: progress)
        return character(size: stage.voiceFaceSize)
            .scaleEffect(size / stage.voiceFaceSize)
            .frame(
                width: size + 2 * LiveVoiceStage.faceInset.width,
                height: size + 2 * LiveVoiceStage.faceInset.height
            )
            .contentShape(Rectangle())
            .gesture(dragFace)
            .onChange(of: faceHeld) { _, held in
                if !held {
                    settleFace(stage)
                }
            }
            .accessibilityAction(named: chatShown ? "Hide chat" : "Show chat", toggleChat)
            .position(center)
    }

    /// Measured on screen because the face itself moves under the finger.
    private var dragFace: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($faceHeld) { _, held, _ in
                held = true
            }
            .onChanged {
                faceDrag = $0
                faceMovedAt = .now
            }
    }

    /// Lifting the finger and a system cancellation both end the hold. Choosing
    /// the end and clearing the drag together keeps the face from doubling back.
    private func settleFace(_ stage: LiveVoiceStage) {
        guard let faceDrag else {
            return
        }
        let release = stage.release(
            chatShown: chatShown,
            drag: faceDrag.translation.height,
            predictedDrag: faceDrag.predictedEndTranslation.height,
            fingerVelocity: faceDrag.velocity.height,
            stillFor: Date.now.timeIntervalSince(faceMovedAt)
        )
        withAnimation(settleAnimation(velocity: release.velocity)) {
            chatShown = release.toChat
            self.faceDrag = nil
        }
    }

    /// Under Reduce Motion the face goes straight to its resting place.
    private func settleAnimation(velocity: Double = 0) -> Animation? {
        reduceMotion ? nil : .interpolatingSpring(duration: 0.34, bounce: 0, initialVelocity: velocity)
    }

    private func toggleChat() {
        withAnimation(settleAnimation()) {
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
            VStack(spacing: 12) {
                if let response = captionedResponse {
                    Text(response.text)
                        .font(.system(size: responseTextSize))
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("voice-response-caption")
                        .accessibilityAddTraits(.updatesFrequently)
                }
                statusContent
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .padding(.vertical, 12)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("voice-response-scroll")
    }

    @ViewBuilder
    private var statusContent: some View {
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
            .fixedSize(horizontal: false, vertical: true)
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
