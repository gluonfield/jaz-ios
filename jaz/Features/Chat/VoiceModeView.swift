import AVFoundation
import SwiftUI

struct VoiceModeView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(StreamCoordinator.self) private var streams
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var sessionID: String
    var onExit: () -> Void

    @State private var phase: VoicePhase = .idle
    @State private var level: CGFloat = 0
    @State private var turns: [VoiceExchange] = []
    @State private var liveAssistant = ""
    @State private var errorText: String?
    @State private var recorder: AVAudioRecorder?
    @State private var recordingURL: URL?
    @State private var audioPlayer: AVAudioPlayer?
    @State private var activeTask: Task<Void, Never>?
    @State private var meteringTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            topBar

            Divider().overlay(JazTheme.border)

            transcript

            VStack(spacing: 18) {
                VoiceOrb(phase: phase, level: level, reduceMotion: reduceMotion)

                VStack(spacing: 7) {
                    Text(phase.status)
                        .font(JazFont.ui(15, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .contentTransition(.opacity)

                    if let errorText {
                        Text(errorText)
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.danger)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 24)
                    }
                }
                .frame(minHeight: 58)

                controls
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .background(.regularMaterial)
        }
        .background(JazTheme.bg)
        .onDisappear {
            cleanupAudio()
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(JazTheme.ink2)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(JazTheme.surface2))
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Close voice mode")

            VStack(alignment: .leading, spacing: 2) {
                Text("Voice")
                    .font(JazFont.ui(17, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(connection.repository?.baseURL ?? "Not connected")
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if phase.isBusy {
                ProgressView()
                    .controlSize(.small)
                    .tint(JazTheme.primary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if turns.isEmpty && liveAssistant.isEmpty {
                        VoiceEmptyState()
                            .padding(.top, 36)
                    }

                    ForEach(turns) { exchange in
                        VoiceExchangeRow(exchange: exchange, live: false)
                    }

                    if !liveAssistant.isEmpty {
                        VoiceExchangeRow(
                            exchange: VoiceExchange(role: .assistant, text: liveAssistant),
                            live: true
                        )
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("voice-bottom")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .scrollIndicators(.hidden)
            .onChange(of: turns.count) { _, _ in
                scrollToBottom(proxy)
            }
            .onChange(of: liveAssistant) { _, _ in
                scrollToBottom(proxy)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button {
                activeTask?.cancel()
                stopRecording()
                phase = .idle
                errorText = nil
                liveAssistant = ""
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(JazTheme.ink2)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(JazTheme.surface2))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!phase.canCancel)
            .opacity(phase.canCancel ? 1 : 0.35)
            .accessibilityLabel("Cancel voice turn")

            Button {
                primaryAction()
            } label: {
                ZStack {
                    Circle()
                        .fill(phase.primaryFill)
                        .frame(width: 76, height: 76)
                    Image(systemName: phase.primaryIcon)
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(phase.primaryForeground)
                }
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!phase.primaryEnabled)
            .accessibilityLabel(phase.primaryAccessibilityLabel)

            Button {
                close()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(JazTheme.ink2)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(JazTheme.surface2))
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Close voice mode")
        }
    }

    private func primaryAction() {
        switch phase {
        case .idle, .failed:
            activeTask?.cancel()
            activeTask = Task { await startRecording() }
        case .recording:
            stopAndSubmitRecording()
        case .transcribing, .thinking, .speaking:
            break
        }
    }

    @MainActor
    private func startRecording() async {
        errorText = nil
        liveAssistant = ""
        guard connection.repository != nil else {
            presentError(APIError.missingRepository.localizedDescription)
            return
        }
        guard await ensureMicrophonePermission() else {
            presentError("Microphone access is disabled for Jaz.")
            return
        }

        do {
            try configureAudioSession()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("jaz-voice-\(UUID().uuidString)")
                .appendingPathExtension("m4a")
            let recorder = try AVAudioRecorder(url: url, settings: recordingSettings)
            recorder.isMeteringEnabled = true
            recorder.prepareToRecord()
            guard recorder.record() else {
                throw VoiceModeError.recordingFailed
            }
            self.recorder = recorder
            recordingURL = url
            phase = .recording
            startMetering()
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func stopAndSubmitRecording() {
        let url = recordingURL
        stopRecording()
        guard let url else {
            presentError("No recording was captured.")
            return
        }
        phase = .transcribing
        activeTask?.cancel()
        activeTask = Task { await submitRecording(url) }
    }

    @MainActor
    private func submitRecording(_ url: URL) async {
        guard let repository = connection.repository else {
            presentError(APIError.missingRepository.localizedDescription)
            return
        }

        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            try? FileManager.default.removeItem(at: url)
            try Task.checkCancellation()

            guard data.count > 800 else {
                phase = .idle
                return
            }

            phase = .transcribing
            let transcript = try await repository.transcribeAudio(
                data: data,
                fileName: url.lastPathComponent,
                mimeType: "audio/mp4"
            ).trimmed
            try Task.checkCancellation()

            guard !transcript.isEmpty else {
                phase = .idle
                return
            }

            turns.append(VoiceExchange(role: .user, text: transcript))
            liveAssistant = ""
            phase = .thinking

            let reply = try await streams.runVoiceTurn(sessionID: sessionID, text: transcript) { delta in
                liveAssistant = delta
            }
            try Task.checkCancellation()

            let trimmedReply = reply.trimmed
            if !trimmedReply.isEmpty {
                turns.append(VoiceExchange(role: .assistant, text: trimmedReply))
            }
            liveAssistant = ""

            await speak(trimmedReply, repository: repository)
        } catch is CancellationError {
            phase = .idle
            liveAssistant = ""
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func speak(_ text: String, repository: any SessionRepository) async {
        guard !text.isEmpty else {
            phase = .idle
            return
        }

        do {
            phase = .speaking
            try configureAudioSession()
            let audio = try await repository.speakAudio(text: text)
            try Task.checkCancellation()
            try await play(audio)
            phase = .idle
        } catch is CancellationError {
            audioPlayer?.stop()
            phase = .idle
        } catch {
            errorText = "Speech playback failed: \(error.localizedDescription)"
            phase = .idle
        }
    }

    @MainActor
    private func play(_ data: Data) async throws {
        audioPlayer?.stop()
        let player = try AVAudioPlayer(data: data)
        player.prepareToPlay()
        audioPlayer = player
        guard player.play() else {
            throw VoiceModeError.playbackFailed
        }

        let duration = player.duration.isFinite ? max(0.4, min(player.duration, 120)) : 0.8
        try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
        if audioPlayer === player {
            audioPlayer = nil
        }
    }

    @MainActor
    private func ensureMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .defaultToSpeaker])
        try session.setActive(true)
    }

    private var recordingSettings: [String: Any] {
        [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
    }

    @MainActor
    private func startMetering() {
        meteringTask?.cancel()
        meteringTask = Task { @MainActor in
            while !Task.isCancelled {
                guard let recorder else { break }
                recorder.updateMeters()
                let power = recorder.averagePower(forChannel: 0)
                let normalized = max(0, min(1, (CGFloat(power) + 55) / 55))
                level = normalized
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    @MainActor
    private func stopRecording() {
        recorder?.stop()
        recorder = nil
        meteringTask?.cancel()
        meteringTask = nil
        level = 0
        recordingURL = nil
    }

    @MainActor
    private func cleanupAudio() {
        activeTask?.cancel()
        activeTask = nil
        let staleRecordingURL = recordingURL
        stopRecording()
        audioPlayer?.stop()
        audioPlayer = nil
        if let staleRecordingURL {
            try? FileManager.default.removeItem(at: staleRecordingURL)
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    @MainActor
    private func close() {
        cleanupAudio()
        onExit()
    }

    @MainActor
    private func presentError(_ message: String) {
        stopRecording()
        phase = .failed
        errorText = message
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard !reduceMotion else {
            proxy.scrollTo("voice-bottom", anchor: .bottom)
            return
        }
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo("voice-bottom", anchor: .bottom)
        }
    }
}

private enum VoicePhase: Equatable {
    case idle
    case recording
    case transcribing
    case thinking
    case speaking
    case failed

    var status: String {
        switch self {
        case .idle: "Ready"
        case .recording: "Listening"
        case .transcribing: "Transcribing"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .failed: "Voice unavailable"
        }
    }

    var isBusy: Bool {
        switch self {
        case .transcribing, .thinking, .speaking:
            true
        case .idle, .recording, .failed:
            false
        }
    }

    var canCancel: Bool {
        switch self {
        case .recording, .transcribing, .thinking, .speaking:
            true
        case .idle, .failed:
            false
        }
    }

    var primaryEnabled: Bool {
        switch self {
        case .idle, .recording, .failed:
            true
        case .transcribing, .thinking, .speaking:
            false
        }
    }

    var primaryIcon: String {
        switch self {
        case .recording:
            "stop.fill"
        case .speaking:
            "speaker.wave.2.fill"
        default:
            "mic.fill"
        }
    }

    var primaryFill: Color {
        switch self {
        case .recording:
            JazTheme.danger
        case .failed:
            JazTheme.dangerSoft
        case .transcribing, .thinking, .speaking:
            JazTheme.surface3
        case .idle:
            JazTheme.primary
        }
    }

    var primaryForeground: Color {
        switch self {
        case .failed:
            JazTheme.danger
        case .transcribing, .thinking, .speaking:
            JazTheme.ink3
        default:
            JazTheme.onPrimary
        }
    }

    var primaryAccessibilityLabel: String {
        switch self {
        case .recording: "Stop recording"
        case .idle, .failed: "Start recording"
        case .transcribing, .thinking, .speaking: status
        }
    }
}

private enum VoiceRole: Hashable {
    case user
    case assistant

    var title: String {
        switch self {
        case .user: "You"
        case .assistant: "Assistant"
        }
    }

    var icon: String {
        switch self {
        case .user: "person.fill"
        case .assistant: "sparkles"
        }
    }

    var tint: Color {
        switch self {
        case .user: JazTheme.primary
        case .assistant: JazTheme.accent
        }
    }
}

private struct VoiceExchange: Identifiable, Hashable {
    let id = UUID()
    var role: VoiceRole
    var text: String
}

private struct VoiceExchangeRow: View {
    var exchange: VoiceExchange
    var live: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: exchange.role.icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(exchange.role.tint)
                .frame(width: 24, height: 24)
                .background(Circle().fill(exchange.role.tint.opacity(0.14)))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(exchange.role.title)
                        .font(JazFont.ui(11, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                    if live {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(JazTheme.primary)
                    }
                }

                Text(exchange.text)
                    .font(JazFont.ui(14))
                    .foregroundStyle(JazTheme.ink)
                    .lineSpacing(2)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(JazTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(live ? JazTheme.primary : JazTheme.border, lineWidth: live ? 0.8 : 0.5)
            )
        }
    }
}

private struct VoiceEmptyState: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(JazTheme.primary)
                .frame(width: 54, height: 54)
                .background(Circle().fill(JazTheme.primarySoft))
            Text("No voice turns yet")
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text("Ready")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct VoiceOrb: View {
    var phase: VoicePhase
    var level: CGFloat
    var reduceMotion: Bool

    private var activeLevel: CGFloat {
        phase == .recording ? max(0.12, level) : phase.isBusy ? 0.35 : 0.08
    }

    private var tint: Color {
        switch phase {
        case .recording:
            JazTheme.danger
        case .failed:
            JazTheme.danger
        case .speaking:
            JazTheme.accent
        case .transcribing, .thinking:
            JazTheme.running
        case .idle:
            JazTheme.primary
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(JazTheme.surface)
                .frame(width: 190, height: 190)
                .overlay(
                    Circle()
                        .strokeBorder(tint.opacity(0.28), lineWidth: 1)
                )

            Circle()
                .strokeBorder(tint.opacity(0.18), lineWidth: 12)
                .frame(width: 146 + activeLevel * 24, height: 146 + activeLevel * 24)

            HStack(alignment: .center, spacing: 5) {
                ForEach(0..<9, id: \.self) { index in
                    let center = CGFloat(4)
                    let distance = abs(CGFloat(index) - center)
                    let height = 20 + activeLevel * (58 - distance * 6)
                    Capsule()
                        .fill(tint)
                        .frame(width: 5, height: max(14, height))
                        .opacity(0.55 + activeLevel * 0.35)
                }
            }
            .frame(height: 84)

            Image(systemName: phase == .speaking ? "speaker.wave.2.fill" : "mic.fill")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(JazTheme.onPrimary)
                .frame(width: 54, height: 54)
                .background(Circle().fill(tint))
                .offset(y: 78)
        }
        .frame(width: 220, height: 224)
        .scaleEffect(!reduceMotion && phase == .recording ? 1 + activeLevel * 0.035 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: activeLevel)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: phase)
    }
}

private enum VoiceModeError: LocalizedError {
    case recordingFailed
    case playbackFailed

    var errorDescription: String? {
        switch self {
        case .recordingFailed:
            "Could not start recording."
        case .playbackFailed:
            "Could not play the voice response."
        }
    }
}
