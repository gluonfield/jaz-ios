import Foundation
import SwiftUI

private let terminalOutputDisplayLimit = 6_000

struct TerminalContextView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore

    var sessionID: String

    private var session: JazSession? {
        sessionStore.details[sessionID]?.session ?? sessionStore.sessions.first { $0.id == sessionID }
    }

    private var cwd: String {
        session?.runtimeRef?.cwd?.trimmed ?? ""
    }

    var body: some View {
        LiveTerminalConsole(sessionID: sessionID, cwd: cwd)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .top)
            .background(JazTheme.bg)
    }
}

private enum LiveTerminalStatus: Hashable {
    case idle
    case connecting
    case connected
    case stopping
    case closed
    case exited(Int?)
    case error

    var label: String {
        switch self {
        case .idle: "Idle"
        case .connecting: "Connecting"
        case .connected: "Live"
        case .stopping: "Stopping"
        case .closed: "Closed"
        case let .exited(code): code.map { "Exit \($0)" } ?? "Exited"
        case .error: "Error"
        }
    }

    var tint: Color {
        switch self {
        case .connected: JazTheme.ok
        case .connecting, .stopping: JazTheme.running
        case .error: JazTheme.danger
        default: JazTheme.ink3
        }
    }

    var canSendInput: Bool {
        self == .connected
    }

    var isExited: Bool {
        if case .exited = self { return true }
        return false
    }
}

private struct TerminalServerMessage: Decodable {
    var type: String
    var data: String?
    var cwd: String?
    var code: Int?
    var error: String?
}

private struct LiveTerminalConsole: View {
    @Environment(ConnectionStore.self) private var connection

    private static let serverMessageDecoder = JSONDecoder()

    var sessionID: String
    var cwd: String

    @State private var status: LiveTerminalStatus = .idle
    @State private var remoteCwd = ""
    @State private var error: String?
    @State private var input = ""
    @State private var output = TerminalOutputBuffer()
    @State private var outputVersion = 0
    @State private var copied = false
    @State private var socket: URLSessionWebSocketTask?
    @State private var receiver: Task<Void, Never>?
    @State private var expectedCloseStatus: LiveTerminalStatus?
    @FocusState private var inputFocused: Bool

    private var displayCwd: String {
        remoteCwd.trimmed.isEmpty ? cwd : remoteCwd
    }

    private var canOpenTerminal: Bool {
        !cwd.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            outputPane
            if let error, !error.isEmpty {
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            inputRow
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusCard, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .onAppear {
            remoteCwd = cwd
            connect()
        }
        .onDisappear {
            disconnect(markClosed: false)
        }
        .onChange(of: sessionID) { _, _ in
            disconnect(markClosed: false)
            output.clear()
            outputVersion += 1
            input = ""
            remoteCwd = cwd
            connect()
        }
        .onChange(of: cwd) { _, next in
            remoteCwd = next
            if next.isEmpty {
                disconnect(markClosed: false)
                status = .idle
            } else if socket == nil {
                connect()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.jazSystem(13, weight: .medium))
                .foregroundStyle(JazTheme.ink3)

            Text(displayCwd.isEmpty ? "No working directory" : displayCwd)
                .font(JazFont.mono(12))
                .foregroundStyle(JazTheme.ink2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            terminalButton(systemImage: "arrow.clockwise", label: "Restart terminal", disabled: !canOpenTerminal, loading: status == .connecting) {
                restart()
            }
            terminalButton(systemImage: copied ? "checkmark" : "doc.on.doc", label: copied ? "Copied terminal output" : "Copy terminal output", disabled: output.isEmpty) {
                copyOutput()
            }
            terminalButton(systemImage: "eraser", label: "Clear terminal", disabled: output.isEmpty) {
                output.clear()
                outputVersion += 1
            }
            terminalButton(systemImage: "power", label: "Terminate terminal", disabled: !canOpenTerminal || status.isExited, danger: true) {
                terminate()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .overlay(alignment: .bottom) {
            Divider().overlay(JazTheme.border)
        }
    }

    private var outputPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(output.isEmpty ? terminalPlaceholder : output.text)
                    .font(JazFont.mono(11))
                    .foregroundStyle(output.isEmpty ? Color.white.opacity(0.46) : Color.white.opacity(0.92))
                    .liveShimmer(active: output.isEmpty && status == .connecting, color: .white.opacity(0.46))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11)

                Color.clear
                    .frame(height: 1)
                    .id("terminal-bottom")
            }
            .frame(minHeight: 230, maxHeight: 320)
            .background(Color(uiColor: UIColor(red: 0.067, green: 0.075, blue: 0.096, alpha: 1)))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
            .onChange(of: outputVersion) { _, _ in
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo("terminal-bottom", anchor: .bottom)
                }
            }
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField(canOpenTerminal ? "Type a command" : "This thread has no working directory", text: $input)
                .font(JazFont.mono(12))
                .foregroundStyle(JazTheme.ink)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.send)
                .focused($inputFocused)
                .disabled(!canOpenTerminal || !status.canSendInput)
                .onSubmit(sendInput)
                .padding(.horizontal, 11)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .fill(JazTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                        .strokeBorder(inputFocused ? JazTheme.primary : JazTheme.border, lineWidth: 0.7)
                )

            Button(action: sendInput) {
                Image(systemName: "arrow.turn.down.left")
                    .font(.jazSystem(13, weight: .bold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(canSendCurrentInput ? JazTheme.primary : JazTheme.surface3))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!canSendCurrentInput)
            .accessibilityLabel("Send terminal input")
        }
    }

    private var canSendCurrentInput: Bool {
        canOpenTerminal && status.canSendInput && !input.isEmpty
    }

    private var terminalPlaceholder: String {
        if !canOpenTerminal { return "This session has no working directory." }
        switch status {
        case .idle, .closed:
            return "Terminal output will appear here."
        case .connecting:
            return "Connecting..."
        default:
            return "Connected. Type a command below."
        }
    }

    private func terminalButton(
        systemImage: String,
        label: String,
        disabled: Bool,
        danger: Bool = false,
        loading: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.jazSystem(13, weight: .medium))
                .foregroundStyle(disabled
                    ? JazTheme.ink3.opacity(0.55)
                    : (danger ? JazTheme.danger : JazTheme.ink2))
                .frame(width: 28, height: 28)
                .liveShimmer(active: loading, color: JazTheme.ink2)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func connect() {
        guard canOpenTerminal else {
            status = .idle
            error = nil
            return
        }
        disconnect(markClosed: false)
        guard let repository = connection.repository else {
            status = .error
            error = APIError.missingRepository.localizedDescription
            return
        }
        status = .connecting
        error = nil
        receiver = Task {
            do {
                let terminal = try await repository.terminalWebSocket(sessionID: sessionID, cols: 96, rows: 28)
                guard !Task.isCancelled else { return }
                socket = terminal
                terminal.resume()
                receive(from: terminal)
            } catch {
                guard !Task.isCancelled else { return }
                status = .error
                self.error = error.localizedDescription
            }
        }
    }

    private func disconnect(markClosed: Bool) {
        expectedCloseStatus = nil
        receiver?.cancel()
        receiver = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        if markClosed {
            status = .closed
        }
    }

    private func receive(from terminal: URLSessionWebSocketTask) {
        receiver = Task {
            while !Task.isCancelled {
                do {
                    let message = try await terminal.receive()
                    await MainActor.run {
                        handle(message, from: terminal)
                    }
                } catch {
                    await MainActor.run {
                        guard socket === terminal else { return }
                        if let expectedCloseStatus {
                            self.expectedCloseStatus = nil
                            if expectedCloseStatus == .connecting {
                                connect()
                            } else {
                                status = expectedCloseStatus
                            }
                        } else if !Task.isCancelled {
                            status = .error
                            self.error = error.localizedDescription
                        }
                    }
                    break
                }
            }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message, from terminal: URLSessionWebSocketTask) {
        guard socket === terminal else { return }
        switch message {
        case let .string(text):
            handleServerText(text)
        case let .data(data):
            if let text = String(data: data, encoding: .utf8) {
                appendOutput(text)
            }
        @unknown default:
            break
        }
    }

    private func handleServerText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let message = try? Self.serverMessageDecoder.decode(TerminalServerMessage.self, from: data)
        else {
            appendOutput(text)
            return
        }

        switch message.type {
        case "ready":
            remoteCwd = message.cwd?.trimmed.isEmpty == false ? message.cwd!.trimmed : cwd
            status = .connected
            error = nil
        case "output":
            appendOutput(message.data ?? "")
            status = .connected
        case "exit":
            expectedCloseStatus = nil
            if let error = message.error?.trimmed, !error.isEmpty {
                self.error = error
            }
            status = .exited(message.code)
        case "error":
            error = message.error ?? "Terminal error."
            status = .error
        default:
            break
        }
    }

    private func appendOutput(_ text: String) {
        guard !text.isEmpty else { return }
        output.append(text)
        outputVersion += 1
    }

    private func sendInput() {
        guard canSendCurrentInput else { return }
        let text = input
        input = ""
        send(["type": "input", "data": text + "\r"])
    }

    private func restart() {
        output.clear()
        outputVersion += 1
        error = nil
        if !sendControl("restart") {
            connect()
        } else {
            expectedCloseStatus = .connecting
            status = .connecting
        }
    }

    private func terminate() {
        status = .stopping
        expectedCloseStatus = .closed
        if !sendControl("terminate") {
            disconnect(markClosed: true)
        }
    }

    private func copyOutput() {
        UIPasteboard.general.string = output.text
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.3))
            copied = false
        }
    }

    private func sendControl(_ type: String) -> Bool {
        send(["type": type])
    }

    @discardableResult
    private func send(_ payload: [String: Any]) -> Bool {
        guard let socket else { return false }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8)
        else { return false }
        socket.send(.string(text)) { error in
            if let error {
                Task { @MainActor in
                    self.error = error.localizedDescription
                    self.status = .error
                }
            }
        }
        return true
    }
}

private struct TerminalOutputBuffer: Equatable {
    private static let maxLines = 500
    private static let maxLineLength = 1_200
    private(set) var lines: [String] = [""]

    var isEmpty: Bool {
        lines.count == 1 && (lines.first ?? "").isEmpty
    }

    var text: String {
        lines.joined(separator: "\n")
    }

    mutating func clear() {
        lines = [""]
    }

    mutating func append(_ raw: String) {
        var escaping = false
        for scalar in raw.unicodeScalars {
            if escaping {
                if scalar.value >= 0x40, scalar.value <= 0x7E {
                    escaping = false
                }
                continue
            }
            if scalar.value == 0x1B {
                escaping = true
                continue
            }
            switch scalar {
            case "\n":
                lines.append("")
            case "\r":
                lines[lines.index(before: lines.endIndex)] = ""
            case "\u{8}":
                if !lines[lines.index(before: lines.endIndex)].isEmpty {
                    lines[lines.index(before: lines.endIndex)].removeLast()
                }
            case "\t":
                appendToCurrentLine("    ")
            default:
                guard scalar.value >= 0x20 || scalar.value == 0x09 else { continue }
                appendToCurrentLine(String(scalar))
            }
            trimIfNeeded()
        }
    }

    private mutating func appendToCurrentLine(_ value: String) {
        let index = lines.index(before: lines.endIndex)
        lines[index] += value
        if lines[index].count > Self.maxLineLength {
            lines[index] = String(lines[index].suffix(Self.maxLineLength))
        }
    }

    private mutating func trimIfNeeded() {
        if lines.count > Self.maxLines {
            lines.removeFirst(lines.count - Self.maxLines)
        }
    }
}
private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
