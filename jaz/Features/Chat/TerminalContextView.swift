import Foundation
import SwiftUI

private let terminalMessageScanLimit = 240
private let terminalEventScanLimit = 360
private let terminalEntryLimit = 80
private let terminalOutputDisplayLimit = 6_000

struct TerminalContextView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(StreamCoordinator.self) private var streams

    var sessionID: String

    private var session: JazSession? {
        sessionStore.details[sessionID]?.session ?? sessionStore.sessions.first { $0.id == sessionID }
    }

    private var cwd: String {
        session?.runtimeRef?.cwd?.trimmed ?? ""
    }

    private var entries: [TerminalEntry] {
        TerminalEntryBuilder.entries(
            detail: sessionStore.details[sessionID],
            liveTurn: streams.liveTurn(for: sessionID),
            liveEvents: streams.events(for: sessionID)
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                LiveTerminalConsole(sessionID: sessionID, cwd: cwd)

                if entries.isEmpty {
                    TerminalEmptyState()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 36)
                } else {
                    ForEach(entries) { entry in
                        TerminalEntryRow(entry: entry)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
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

    // Mirrors `TerminalPanel`'s toolbar from the frontend:
    // `flex h-11 items-center gap-1.5 border-b border-border px-2.5`
    // with a terminal glyph + cwd path + small icon buttons. No "Live"
    // pill, no big colored circles.
    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(JazTheme.ink3)

            Text(displayCwd.isEmpty ? "No working directory" : displayCwd)
                .font(JazFont.mono(12))
                .foregroundStyle(JazTheme.ink2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            terminalButton(systemImage: status == .connecting ? "arrow.clockwise" : "arrow.clockwise", label: "Restart terminal", disabled: !canOpenTerminal, spinning: status == .connecting) {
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
                    .font(.system(size: 13, weight: .bold))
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
        spinning: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(disabled
                    ? JazTheme.ink3.opacity(0.55)
                    : (danger ? JazTheme.danger : JazTheme.ink2))
                .frame(width: 28, height: 28)
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: spinning)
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
        do {
            let terminal = try repository.terminalWebSocket(sessionID: sessionID, cols: 96, rows: 28)
            socket = terminal
            status = .connecting
            error = nil
            terminal.resume()
            receive(from: terminal)
        } catch {
            status = .error
            self.error = error.localizedDescription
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
              let message = try? JSONDecoder().decode(TerminalServerMessage.self, from: data)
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

private struct TerminalStatusBadge: View {
    var status: LiveTerminalStatus

    var body: some View {
        Text(status.label)
            .font(JazFont.mono(10, weight: .medium))
            .foregroundStyle(status.tint)
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(status.tint.opacity(0.13)))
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

private struct TerminalEntry: Identifiable, Hashable {
    enum Status: Hashable {
        case running
        case success
        case error
        case unknown
    }

    var id: String
    var title: String
    var toolName: String
    var input: String?
    var output: String?
    var status: Status
    var source: String
    var at: Date?
    var atLabel: String
    var commandLike: Bool

    var detailIsEmpty: Bool {
        input?.trimmed.isEmpty != false && output?.trimmed.isEmpty != false
    }
}

@MainActor
private enum TerminalEntryBuilder {
    static func entries(detail: ThreadDetail?, liveTurn: LiveTurn?, liveEvents: [SessionEvent]) -> [TerminalEntry] {
        var collected: [TerminalEntry] = []
        if let liveTurn {
            collected += entries(from: liveTurn)
        }
        if let detail {
            collected += entries(fromMessages: detail.messages)
            collected += entries(fromEvents: detail.events, source: "history")
        }
        collected += entries(fromEvents: liveEvents, source: "live")

        var seen = Set<String>()
        let unique = collected.filter { entry in
            let key = entry.id
            return seen.insert(key).inserted
        }

        return unique
            .sorted { lhs, rhs in
                switch (lhs.at, rhs.at) {
                case let (l?, r?):
                    return l > r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.title < rhs.title
                }
            }
            .prefix(terminalEntryLimit)
            .map { $0 }
    }

    private static func entries(fromMessages messages: [ChatMessage]) -> [TerminalEntry] {
        messages
            .suffix(terminalMessageScanLimit)
            .flatMap { message -> [TerminalEntry] in
                let at = ISODate.parse(message.createdAt)
                return message.blocks
                    .filter { block in
                        block.type == "tool" &&
                            !ToolRendering.isHiddenToolName(block.name) &&
                            !ToolRendering.isArtifactToolName(block.name)
                    }
                    .map { block in
                        let parsed = TerminalPayloadParser.payload(input: block.inputJSON, result: block.result, toolName: block.name)
                        return TerminalEntry(
                            id: "message:\(message.seq):\(block.stableID)",
                            title: parsed.title,
                            toolName: block.name ?? "tool",
                            input: parsed.input,
                            output: parsed.output,
                            status: parsed.status,
                            source: "message",
                            at: at,
                            atLabel: at.map(RelativeTime.string) ?? "",
                            commandLike: parsed.commandLike
                        )
                    }
            }
    }

    private static func entries(fromEvents events: [SessionEvent], source: String) -> [TerminalEntry] {
        events
            .suffix(terminalEventScanLimit)
            .flatMap { event -> [TerminalEntry] in
                guard let acp = event.acp,
                      let calls = acp.toolCalls,
                      !calls.isEmpty
                else { return [] }
                let at = ISODate.parse(event.at)
                return calls.map { call in
                    let title = call.title?.trimmed.isEmpty == false ? call.title!.trimmed : call.id
                    return TerminalEntry(
                        id: "\(source):\(event.id):\(call.id)",
                        title: title,
                        toolName: "agent tool",
                        input: nil,
                        output: nil,
                        status: status(from: call.status),
                        source: acp.agent.isEmpty ? source : acp.agent,
                        at: at,
                        atLabel: at.map(RelativeTime.string) ?? "",
                        commandLike: SessionEventLogic.toolGroupKey(call) == "command"
                    )
                }
            }
    }

    private static func entries(from liveTurn: LiveTurn) -> [TerminalEntry] {
        liveTurn.tools.map { tool in
            let parsed = TerminalPayloadParser.payload(input: tool.arguments, result: tool.result, toolName: tool.name)
            return TerminalEntry(
                id: "live:\(liveTurn.sessionID):\(tool.id)",
                title: parsed.title,
                toolName: tool.name,
                input: parsed.input,
                output: parsed.output,
                status: tool.result == nil ? .running : parsed.status,
                source: "live",
                at: liveTurn.at,
                atLabel: RelativeTime.string(from: liveTurn.at),
                commandLike: parsed.commandLike
            )
        }
    }

    private static func status(from raw: String?) -> TerminalEntry.Status {
        let status = (raw ?? "").trimmed.lowercased()
        if status.isEmpty { return .unknown }
        if ["running", "pending", "in_progress"].contains(status) { return .running }
        if ["error", "failed", "cancelled"].contains(status) { return .error }
        if ["complete", "completed", "success", "succeeded", "done"].contains(status) { return .success }
        return .unknown
    }
}

private enum TerminalPayloadParser {
    struct Parsed {
        var title: String
        var input: String?
        var output: String?
        var status: TerminalEntry.Status
        var commandLike: Bool
    }

    static func payload(input rawInput: String?, result rawResult: String?, toolName: String?) -> Parsed {
        let inputObject = object(from: rawInput)
        let resultObject = object(from: rawResult)
        let command = commandTitle(from: inputObject)
        let fallbackTitle = displayName(toolName)
        let title = command?.trimmed.isEmpty == false ? command!.trimmed : fallbackTitle
        let input = command == nil ? summarized(inputObject, raw: rawInput) : summarizedCommandInput(inputObject, raw: rawInput)
        let output = outputText(resultObject, raw: rawResult)
        let status = resultStatus(resultObject, raw: rawResult)

        return Parsed(
            title: title,
            input: input,
            output: output,
            status: rawResult == nil ? .running : status,
            commandLike: command != nil || looksCommandLike(toolName ?? title)
        )
    }

    private static func commandTitle(from object: [String: Any]?) -> String? {
        guard let object else { return nil }
        for key in ["command", "cmd", "shell", "script"] {
            if let value = object[key] as? String, !value.trimmed.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func summarizedCommandInput(_ object: [String: Any]?, raw: String?) -> String? {
        guard let object else { return raw?.trimmed.nilIfEmpty }
        let fields = ["cwd", "timeout", "description", "justification"]
            .compactMap { key -> String? in
                guard let value = object[key] else { return nil }
                let rendered = scalarString(value)
                return rendered.isEmpty ? nil : "\(key): \(rendered)"
            }
        if fields.isEmpty { return nil }
        return fields.joined(separator: "\n")
    }

    private static func summarized(_ object: [String: Any]?, raw: String?) -> String? {
        guard let object else { return raw?.trimmed.nilIfEmpty }
        let preferred = ["path", "pattern", "query", "url", "title", "name"]
            .compactMap { key -> String? in
                guard let value = object[key] else { return nil }
                let rendered = scalarString(value)
                return rendered.isEmpty ? nil : "\(key): \(rendered)"
            }
        if !preferred.isEmpty {
            return preferred.joined(separator: "\n")
        }
        return prettyJSON(object)
    }

    private static func outputText(_ object: [String: Any]?, raw: String?) -> String? {
        guard let object else { return raw?.trimmed.nilIfEmpty }
        for key in ["output", "stdout", "stderr", "result", "message", "error"] {
            if let value = object[key] as? String, !value.trimmed.isEmpty {
                return value
            }
        }
        return prettyJSON(object)
    }

    private static func resultStatus(_ object: [String: Any]?, raw: String?) -> TerminalEntry.Status {
        let status = (object?["status"] as? String ?? "").trimmed.lowercased()
        if ["error", "failed", "cancelled"].contains(status) { return .error }
        if ["ok", "success", "succeeded", "completed", "done"].contains(status) { return .success }
        if raw?.trimmed.isEmpty == false { return .success }
        return .unknown
    }

    private static func object(from raw: String?) -> [String: Any]? {
        guard let raw,
              let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data)
        else { return nil }
        return parsed as? [String: Any]
    }

    private static func prettyJSON(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        return text.trimmed.nilIfEmpty
    }

    private static func scalarString(_ value: Any) -> String {
        switch value {
        case let string as String:
            return string.trimmed
        case let number as NSNumber:
            return number.stringValue
        case let values as [String]:
            return values.joined(separator: ", ")
        default:
            return String(describing: value).trimmed
        }
    }

    private static func displayName(_ toolName: String?) -> String {
        let raw = (toolName ?? "tool").trimmed
        guard !raw.isEmpty else { return "tool" }
        return raw
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ":", with: " ")
    }

    private static func looksCommandLike(_ value: String) -> Bool {
        value.range(
            of: #"^(command\s+-v|npx\s|npm\s|bun\s|go\s|git\s|python3?\s|tidy\s|wc\s|rg\s|xcodebuild\s|swift\s)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }
}

private struct TerminalSummary: View {
    var entries: [TerminalEntry]

    private var runningCount: Int {
        entries.filter { $0.status == .running }.count
    }

    private var commandCount: Int {
        entries.filter(\.commandLike).count
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(JazTheme.primary)
            Text("\(entries.count) recent run\(entries.count == 1 ? "" : "s")")
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            if commandCount > 0 {
                TerminalPill(text: "\(commandCount) command\(commandCount == 1 ? "" : "s")", tint: JazTheme.accent)
            }
            if runningCount > 0 {
                TerminalPill(text: "\(runningCount) running", tint: JazTheme.running)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .jazPanelBackground(cornerRadius: JazTheme.radiusControl)
    }
}

private struct TerminalEntryRow: View {
    var entry: TerminalEntry
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                if !entry.detailIsEmpty {
                    withAnimation(.easeOut(duration: 0.16)) {
                        expanded.toggle()
                    }
                }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    TerminalStatusDot(status: entry.status)
                        .padding(.top, 5)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 7) {
                            Text(entry.title)
                                .font(JazFont.mono(12, weight: .semibold))
                                .foregroundStyle(JazTheme.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            if !entry.detailIsEmpty {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(JazTheme.ink3)
                                    .rotationEffect(.degrees(expanded ? 90 : 0))
                            }
                        }

                        HStack(spacing: 6) {
                            TerminalPill(text: statusLabel, tint: statusColor)
                            TerminalPill(text: entry.source, tint: JazTheme.primary)
                            if !entry.atLabel.isEmpty {
                                Text(entry.atLabel)
                                    .font(JazFont.mono(11))
                                    .foregroundStyle(JazTheme.ink3)
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let input = entry.input?.trimmed, !input.isEmpty {
                        TerminalBlock(title: "Input", text: input)
                    }
                    if let output = entry.output?.trimmed, !output.isEmpty {
                        TerminalBlock(title: "Output", text: output)
                    }
                }
                .padding(.leading, 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .jazPanelBackground(cornerRadius: JazTheme.radiusControl)
    }

    private var statusLabel: String {
        switch entry.status {
        case .running: return "running"
        case .success: return "done"
        case .error: return "error"
        case .unknown: return "tool"
        }
    }

    private var statusColor: Color {
        switch entry.status {
        case .running: return JazTheme.running
        case .success: return JazTheme.ok
        case .error: return JazTheme.danger
        case .unknown: return JazTheme.ink3
        }
    }
}

private struct TerminalBlock: View {
    var title: String
    var text: String

    private var clipped: (text: String, truncated: Bool) {
        guard text.count > terminalOutputDisplayLimit else { return (text, false) }
        return (String(text.prefix(terminalOutputDisplayLimit)), true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                    .font(JazFont.mono(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                Spacer()
                if clipped.truncated {
                    Text("truncated")
                        .font(JazFont.mono(10, weight: .medium))
                        .foregroundStyle(JazTheme.warning)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(JazTheme.surface2)

            ScrollView(.horizontal) {
                Text(clipped.text + (clipped.truncated ? "\n\n... output truncated" : ""))
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink2)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(JazTheme.bg)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }
}

private struct TerminalStatusDot: View {
    var status: TerminalEntry.Status

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay {
                if status == .running {
                    Circle()
                        .stroke(color.opacity(0.35), lineWidth: 4)
                }
            }
            .accessibilityLabel(accessibilityLabel)
    }

    private var color: Color {
        switch status {
        case .running: return JazTheme.running
        case .success: return JazTheme.ok
        case .error: return JazTheme.danger
        case .unknown: return JazTheme.ink3
        }
    }

    private var accessibilityLabel: String {
        switch status {
        case .running: return "Running"
        case .success: return "Done"
        case .error: return "Error"
        case .unknown: return "Tool"
        }
    }
}

private struct TerminalPill: View {
    var text: String
    var tint: Color

    var body: some View {
        Text(text)
            .font(JazFont.mono(10, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(tint.opacity(0.13)))
    }
}

private struct TerminalEmptyState: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text("No terminal activity")
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text("Tool and command runs will appear here as the thread works.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
