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
            VoiceModeView(target: .conversation(sessionID, bot.map(VoiceBot.init))) { _ in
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
    enum Target {
        case primaryBot
        case conversation(String, VoiceBot?)
    }

    private struct Call {
        let id: UUID?
        let bot: VoiceBot?
        let voice: LiveVoiceSession
        let repositoryID: ObjectIdentifier
        let cachedHistory: [LiveVoiceChatLine]?

        var history: [LiveVoiceChatLine] {
            if let cachedHistory { return cachedHistory }
            guard let snapshot = voice.initialHistory else { return [] }
            return bot == nil
                ? LiveVoiceChatLine.threadHistory(messages: snapshot.messages ?? [])
                : LiveVoiceChatLine.botHistory(messages: snapshot.messages ?? [], events: snapshot.events ?? [])
        }
    }

    private enum Launch {
        case opening
        case unavailable(String)
        case active(Call)
    }

    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessions
    @Environment(SystemIntegrationStore.self) private var system
    @Environment(LiveVoiceStore.self) private var liveVoice: LiveVoiceStore?
    @State private var launch: Launch = .opening

    var target: Target
    var onResolve: (String) -> Void = { _ in }
    var onExit: (String?) -> Void

    private var call: Call? {
        if case let .active(call) = launch { return call }
        return nil
    }

    private var isPrimaryShortcut: Bool {
        if case .primaryBot = target { return true }
        return false
    }

    private var openingBot: VoiceBot? {
        switch target {
        case .primaryBot: connection.cachedPrimaryVoiceBot
        case let .conversation(_, bot): bot
        }
    }

    var body: some View {
        Group {
            if case let .unavailable(message) = launch {
                ContentUnavailableView {
                    Label("Voice unavailable", systemImage: "waveform")
                } description: {
                    Text(message)
                } actions: {
                    Button("Close", action: close)
                }
            } else {
                LiveVoiceScreen(voice: call?.voice, bot: call?.bot ?? openingBot, history: call?.history ?? [], onExit: close)
            }
        }
        .background(.black)
        .preferredColorScheme(.dark)
        .task(id: connection.repository.map(ObjectIdentifier.init)) {
            await startCall()
        }
        .onChange(of: call?.voice.phase) { _, phase in
            guard let call else { return }
            if call.voice.endRequested, phase == .off || phase == .error {
                if let callID = call.id {
                    liveVoice?.clearIfFinished(callID)
                }
                onExit(call.voice.missingConversation ? nil : call.bot?.id)
            } else if isPrimaryShortcut, phase == .error, call.voice.missingConversation {
                if let repository = connection.repository, ObjectIdentifier(repository) == call.repositoryID,
                   connection.cachedPrimaryVoiceBot?.id == call.bot?.id {
                    connection.rememberPrimaryVoiceBot(nil, from: repository)
                }
                launch = .unavailable(call.voice.error)
                if let callID = call.id {
                    liveVoice?.clearIfFinished(callID)
                } else {
                    call.voice.dispose()
                }
            } else if isPrimaryShortcut, phase == .error, call.voice.settings?.unavailableReason != nil {
                if let callID = call.id {
                    liveVoice?.clearIfFinished(callID)
                }
                onExit(call.bot?.id)
            }
        }
        .onChange(of: connection.repository.map(ObjectIdentifier.init)) { _, repositoryID in
            if let call, call.repositoryID != repositoryID {
                onExit(nil)
            }
        }
        .onDisappear {
            guard let call else { return }
            if let callID = call.id {
                liveVoice?.clearIfFinished(callID)
            } else {
                call.voice.dispose()
            }
        }
    }

    private func startCall() async {
        guard call == nil else { return }
        if let active = liveVoice?.activeCall,
           active.voice.phase == .connecting || active.voice.phase == .listening,
           matches(active) {
            launch = .active(Call(
                id: active.id,
                bot: active.bot,
                voice: active.voice,
                repositoryID: active.repositoryID,
                cachedHistory: active.cachedHistory
            ))
            onResolve(active.sessionID)
            return
        }
        launch = .opening
        guard let repository = await connection.restoredRepository() else {
            if !Task.isCancelled { launch = .unavailable(APIError.missingRepository.localizedDescription) }
            return
        }
        let sessionID: String
        let bot: VoiceBot?
        switch target {
        case let .conversation(id, voiceBot):
            sessionID = id
            bot = voiceBot
        case .primaryBot:
            do {
                bot = try await connection.primaryBotForVoice(from: repository)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { launch = .unavailable(error.localizedDescription) }
                return
            }
            guard let bot else {
                launch = .unavailable("This Jaz workspace has no primary bot.")
                return
            }
            sessionID = bot.id
        }
        guard !Task.isCancelled, call == nil, connection.repository === repository else { return }
        guard let local = repository as? RemoteSessionRepository else {
            if isPrimaryShortcut {
                onExit(bot?.id)
            } else {
                launch = .unavailable("Voice mode requires a local Jaz server.")
            }
            return
        }
        let detail = sessions.details[sessionID]
        let cachedHistory = (isPrimaryShortcut ? nil : detail).map { detail in
            bot == nil
                ? LiveVoiceChatLine.threadHistory(messages: detail.messages)
                : LiveVoiceChatLine.botHistory(messages: detail.messages, events: detail.events)
        }
        if let liveVoice {
            let active = liveVoice.attachOrStart(
                sessionID: sessionID,
                bot: bot,
                repository: local,
                cachedHistory: cachedHistory,
                isPrimaryShortcut: isPrimaryShortcut
            )
            launch = .active(Call(
                id: active.id,
                bot: active.bot,
                voice: active.voice,
                repositoryID: active.repositoryID,
                cachedHistory: active.cachedHistory
            ))
            onResolve(sessionID)
        } else {
            let voice = local.makeLiveVoiceSession(sessionID: sessionID)
            let conversation = detail?.session
            voice.activity.title = bot?.name ?? conversation?.title ?? conversation?.slug ?? "Jaz"
            voice.activity.kind = bot == nil ? "chat" : "bot"
            voice.activity.avatars = bot.map { [$0.avatar] } ?? []
            voice.activity.installationID = system.currentInstallationID
            launch = .active(Call(id: nil, bot: bot, voice: voice, repositoryID: ObjectIdentifier(repository), cachedHistory: cachedHistory))
            onResolve(sessionID)
            voice.start()
        }
    }

    private func matches(_ active: LiveVoiceStore.ActiveCall) -> Bool {
        switch target {
        case .primaryBot:
            return active.isPrimaryShortcut
        case let .conversation(id, _):
            return active.sessionID == id
        }
    }

    private func close() {
        guard let call, call.voice.phase != .off, call.voice.phase != .error else {
            onExit(call?.bot?.id)
            return
        }
        call.voice.end()
    }
}

struct LiveVoiceScreen: View {
    var voice: LiveVoiceSession?
    /// A bot speaks with its own face; anything else with Jaz's.
    var bot: VoiceBot?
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

    private var phase: LiveVoiceSession.Phase { voice?.phase ?? .connecting }
    private var muted: Bool { voice?.muted ?? false }
    private var working: Bool { voice?.working ?? false }
    private var level: Double { voice?.level ?? 0 }
    private var error: String { voice?.error ?? "" }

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
                    .disabled(voice == nil)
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
                    LiveVoiceCaptureWave(level: voice?.microphoneLevel ?? 0, phase: phase, muted: muted)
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
                if let voice {
                    LiveVoiceSettingsView(voice: voice)
                }
            }
        }
        .tint(.white)
        .accessibilityIdentifier("live-voice-screen")
    }

    /// The chat stays mounted beneath one face, so a drag only ever moves things.
    private func stageContent(_ stage: LiveVoiceStage) -> some View {
        let progress = stage.progress(chatShown: chatShown, drag: faceDrag?.translation.height ?? 0)
        return ZStack {
            Color.black.ignoresSafeArea()
            LiveVoiceChatLog(lines: LiveVoiceChatLine.conversation(history: history, messages: voice?.messages ?? []))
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
              let response = voice?.messages.last(where: { $0.role == "assistant" }),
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
        switch phase {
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
                    mood: phase == .connecting || working ? .working : .idle,
                    live: true
                )
                .scaleEffect(1 + 0.08 * min(1, level))
                .animation(.easeOut(duration: 0.12), value: level)
                .frame(width: size, height: size)
            } else {
                LiveVoiceCharacter(
                    level: level,
                    phase: phase,
                    muted: muted,
                    working: working
                )
                .frame(width: size, height: size)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(bot.map { "\($0.name) voice" } ?? "Jaz voice")
        .accessibilityValue(status ?? (muted ? "Microphone muted" : working ? "Working" : "Microphone on"))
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
                    active: phase == .connecting || phase == .ending,
                    color: .white.opacity(0.5)
                )
                .contentTransition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
        }
        if !error.isEmpty {
            ScrollView {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: 78)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let voice, phase == .error || phase == .off {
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
        if error.localizedCaseInsensitiveContains("microphone") {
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
                .disabled(phase != .listening)
                .accessibilityLabel("Type a message")
                TextField("Ask \(bot?.name ?? "Jaz")", text: $draft, axis: .vertical)
                    .font(.system(size: 17))
                    .lineLimit(1...4)
                    .focused($textFocused)
                    .submitLabel(.send)
                    .onSubmit(sendText)
                    .padding(.vertical, 13)
                    .padding(.trailing, draft.trimmed.isEmpty ? 14 : 0)
                    .disabled(phase != .listening)
                if !draft.trimmed.isEmpty {
                    Button(action: sendText) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 27))
                            .frame(width: 44, height: 48)
                    }
                    .disabled(phase != .listening || sendingText)
                    .accessibilityLabel("Send message")
                }
            }
            .background(Color(white: 0.065), in: RoundedRectangle(cornerRadius: 27))
            .overlay {
                RoundedRectangle(cornerRadius: 27)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
            Button {
                voice?.toggleMute()
            } label: {
                Image(systemName: muted ? "mic.slash" : "mic")
                    .font(.system(size: 21, weight: .medium))
                    .frame(width: 50, height: 50)
                    .background(Color(white: muted ? 0.16 : 0.065), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
            }
            .disabled(phase != .listening)
            .accessibilityLabel(muted ? "Unmute microphone" : "Mute microphone")
            .accessibilityValue(muted ? "Muted" : (phase == .listening ? "On" : "Unavailable"))
            Button(action: onExit) {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.black)
                    .liveShimmer(active: phase == .ending, color: .black)
                    .frame(width: 50, height: 50)
                    .background(.white, in: Circle())
            }
            .disabled(phase == .ending)
            .accessibilityLabel("End voice conversation")
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(.white)
    }

    private func sendText() {
        let text = draft.trimmed
        guard let voice, !text.isEmpty, phase == .listening, !sendingText else { return }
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
