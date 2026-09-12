import SwiftUI
import UIKit

struct VoiceModeView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(\.scenePhase) private var scenePhase
    @State private var voice: LiveVoiceSession?
    @State private var setupError = ""
    @State private var closing = false

    var sessionID: String
    var onExit: () -> Void

    var body: some View {
        Group {
            if let voice {
                LiveVoiceScreen(voice: voice, onExit: close)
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
            voice = session
            session.start()
        }
        .onChange(of: voice?.phase) { _, phase in
            if closing && (phase == .off || phase == .error) {
                onExit()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                close()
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
    var onExit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var transcriptPresented = false
    @State private var settingsPresented = false
    @State private var draft = ""
    @State private var sendingText = false
    @FocusState private var textFocused: Bool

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

                    if geometry.size.height < 360 {
                        HStack(spacing: 24) {
                            if geometry.size.height > 160 {
                                orb(size: min(geometry.size.height * 0.7, 180))
                            }
                            ScrollView {
                                statusView
                                    .frame(maxWidth: 360)
                                    .padding(.vertical, 12)
                            }
                            .frame(maxWidth: 360)
                        }
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(spacing: 24) {
                            Spacer(minLength: 8)
                            orb(size: min(geometry.size.width * 0.56, 320))
                            statusView
                                .frame(maxWidth: 360)
                                .padding(.horizontal, 28)
                            Spacer(minLength: 8)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        transcriptPresented = true
                    } label: {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 21, weight: .medium))
                    }
                    .accessibilityLabel("Show conversation transcript")
                }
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
                controls
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
                    .background(.black)
            }
            .sheet(isPresented: $transcriptPresented) {
                transcript
            }
            .sheet(isPresented: $settingsPresented) {
                LiveVoiceSettingsView(voice: voice)
            }
        }
        .tint(.white)
    }

    private var status: String {
        switch voice.phase {
        case .off:
            "Voice ended"
        case .connecting:
            "Connecting…"
        case .listening:
            voice.muted ? "Microphone muted" : voice.working ? "Your agent is working" : "Listening"
        case .ending:
            "Ending conversation…"
        case .error:
            "Voice disconnected"
        }
    }

    private func orb(size: CGFloat) -> some View {
        LiveVoiceOrb(
            level: voice.level,
            active: voice.phase == .listening,
            working: voice.working,
            reduceMotion: reduceMotion
        )
        .frame(width: size, height: size)
        .accessibilityLabel("Jaz voice")
        .accessibilityValue(status)
    }

    private var statusView: some View {
        VStack(spacing: 12) {
            Text(status)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.5))
                .liveShimmer(
                    active: voice.phase == .connecting || voice.phase == .ending || (voice.phase == .listening && voice.working && !voice.muted),
                    color: .white.opacity(0.5)
                )
                .contentTransition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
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
                Button("Reconnect") {
                    voice.start()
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
        .frame(minHeight: 40)
    }

    private var controls: some View {
        HStack(alignment: .bottom, spacing: 10) {
            HStack(alignment: .bottom, spacing: 2) {
                Menu {
                    Button("Conversation transcript", systemImage: "text.alignleft") {
                        transcriptPresented = true
                    }
                    Button("Type a message", systemImage: "keyboard") {
                        textFocused = true
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .regular))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Conversation options")
                TextField("Ask Jaz", text: $draft, axis: .vertical)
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

    private var transcript: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if voice.messages.isEmpty {
                            ContentUnavailableView(
                                "Your conversation appears here",
                                systemImage: "waveform",
                                description: Text("Speak naturally or type a message.")
                            )
                        }
                        ForEach(voice.messages) { message in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(message.role == "user" ? "You" : "Jaz")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Text(message.text)
                                    .font(.system(size: 17))
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(message.id)
                        }
                    }
                    .padding(24)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: voice.messages.count) { _, _ in
                    if let last = voice.messages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .navigationTitle("Conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        transcriptPresented = false
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }
}
