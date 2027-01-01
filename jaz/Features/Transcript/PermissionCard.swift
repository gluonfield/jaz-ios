// Permission & interactive-question cards: the approval card, its location
// pill / option chips, and the question option rows and progress dots.
// Extracted from the former TranscriptComponents grab-bag.

import SwiftUI

private struct QuestionAnswer {
    var choices: [String] = []
    var other = ""

    var values: [String] {
        choices + [other.trimmed].filter { !$0.isEmpty }
    }

    mutating func toggle(_ choice: String) {
        if let index = choices.firstIndex(of: choice) {
            choices.remove(at: index)
        } else {
            choices.append(choice)
        }
    }
}

struct PermissionCard: View {
    @Environment(StreamCoordinator.self) private var streams
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var event: SessionEvent
    var permission: ACPPermission
    var resolution: ACPPermission?
    var onOpenFileReference: (FileReference) -> Void = { _ in }
    var findHighlight: TextFindHighlight?
    var onAnswered: () async -> Void = {}

    @State private var selectedOption = ""
    @State private var text = ""
    @State private var answers: [String: QuestionAnswer] = [:]
    @State private var pending = false
    @State private var error: String?
    @State private var localAnswered = false
    @State private var questionIndex = 0
    @State private var questionDirection = 1
    @State private var expandedAfterSettlement = false

    private var status: String {
        SessionEventLogic.normalized(resolution?.status ?? permission.status)
    }

    private var selectedPermissionID: String {
        if !selectedOption.isEmpty { return selectedOption }
        if let id = resolution?.selectedOptionID, !id.isEmpty { return id }
        return permission.selectedOptionID ?? ""
    }

    private var selectedPermissionName: String? {
        let id = selectedPermissionID
        guard !id.isEmpty else { return nil }
        return permission.options?.first { $0.id == id }?.name ?? id
    }

    private var isCancelled: Bool {
        status == "cancelled"
    }

    private var isAnswered: Bool {
        localAnswered ||
            status == "selected" ||
            status == "approved" ||
            status == "rejected" ||
            !selectedPermissionID.isEmpty
    }

    private var isSettled: Bool {
        isAnswered || isCancelled
    }

    private var statusLabel: String {
        if isCancelled { return "Cancelled" }
        if let selectedPermissionName { return selectedPermissionName }
        if status == "approved" { return "Approved" }
        if status == "rejected" { return "Rejected" }
        return "Answered"
    }

    private var statusIcon: String {
        isCancelled ? "xmark.circle.fill" : "checkmark.circle.fill"
    }

    private var statusColor: Color {
        isCancelled ? JazTheme.danger : JazTheme.ok
    }

    private var permissionTitle: String {
        permission.title?.nilIfEmpty ?? (permission.questions?.isEmpty == false ? "Clarifying questions" : "Permission requested")
    }

    private var collapsedQuestionSummary: String {
        let count = permission.questions?.count ?? 0
        return "Asked \(count) question\(count == 1 ? "" : "s")\(isCancelled ? " · cancelled" : "")"
    }

    private var revealForFind: Bool {
        containsFindQuery(permissionSearchText, highlight: findHighlight)
    }

    private var permissionSearchText: String {
        var parts = [permissionTitle, permission.status, resolution?.status, selectedPermissionName, selectedPermissionID]
            .compactMap { $0 }
        parts += (permission.options ?? []).flatMap { option in
            [option.name, option.kind].compactMap { $0 }
        }
        parts += (permission.locations ?? []).map { location in
            if let line = location.line {
                return "\(location.path):\(line)"
            }
            return location.path
        }
        parts += (permission.questions ?? []).flatMap { question in
            [question.header, question.question].compactMap { $0 } +
                (question.options ?? []).flatMap { option in
                    [option.label, option.description].compactMap { $0 }
                }
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        if let questions = permission.questions, !questions.isEmpty, isSettled, !expandedAfterSettlement, !revealForFind {
            Button {
                withAnimation(.easeOut(duration: reduceMotion ? 0.01 : 0.16)) {
                    expandedAfterSettlement = true
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.jazSystem(11, weight: .semibold))
                    Text(highlightedInlineText(
                        collapsedQuestionSummary,
                        font: JazFont.mono(12),
                        color: JazTheme.ink3,
                        findHighlight: findHighlight
                    ))
                        .lineLimit(1)
                }
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 4)
                .frame(minHeight: 40)
            }
            .buttonStyle(.plain)
        } else {
            permissionPanel
        }
    }

    private var permissionPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            permissionHeader

            if let questions = permission.questions, !questions.isEmpty {
                questionsView(questions)
            } else {
                optionsView
            }

            if let error {
                Text(error)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.danger)
            }
        }
        .padding(12)
        .jazPanelBackground()
    }

    private var permissionHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(highlightedInlineText(
                    permissionTitle,
                    font: JazFont.ui(13, weight: .semibold),
                    color: JazTheme.ink,
                    findHighlight: findHighlight
                ))
                    .lineLimit(2)

                if let locations = permission.locations, !locations.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(locations, id: \.self) { location in
                            PermissionLocationPill(
                                location: location,
                                onOpenFileReference: onOpenFileReference,
                                findHighlight: findHighlight
                            )
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            if isSettled {
                HStack(spacing: 4) {
                    Image(systemName: statusIcon)
                        .font(.jazSystem(11, weight: .medium))
                    Text(highlightedInlineText(
                        statusLabel,
                        font: JazFont.ui(11, weight: .medium),
                        color: statusColor,
                        findHighlight: findHighlight
                    ))
                }
                .foregroundStyle(statusColor)
                .lineLimit(1)
            } else if let questions = permission.questions, questions.count > 1 {
                Text("\(safeQuestionIndex(for: questions) + 1) / \(questions.count)")
                    .font(JazFont.mono(11, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func questionsView(_ questions: [ACPQuestion]) -> some View {
        let safeIndex = safeQuestionIndex(for: questions)
        let current = questions[safeIndex]
        let isFirst = safeIndex == 0
        let isLast = safeIndex == questions.count - 1

        VStack(alignment: .leading, spacing: 12) {
            questionBody(current, questions: questions, index: safeIndex)
                .id(current.id)
                .transition(
                    .opacity.combined(
                        with: .move(edge: questionDirection >= 0 ? .trailing : .leading)
                    )
                )
                .frame(minHeight: 124, alignment: .topLeading)

            HStack(spacing: 10) {
                Button {
                    goToQuestion(safeIndex - 1, total: questions.count)
                } label: {
                    Label("Back", systemImage: "arrow.left")
                        .font(JazFont.ui(12, weight: .medium))
                        .foregroundStyle(JazTheme.ink2)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 40)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(isFirst)
                .opacity(isFirst ? 0 : 1)

                Spacer(minLength: 4)

                if questions.count > 1 {
                    QuestionDots(
                        questions: questions,
                        currentIndex: safeIndex,
                        answers: answers
                    ) { index in
                        goToQuestion(index, total: questions.count)
                    }
                }

                Spacer(minLength: 4)

                if !isLast {
                    Button {
                        goToQuestion(safeIndex + 1, total: questions.count)
                    } label: {
                        HStack(spacing: 5) {
                            Text("Next")
                            Image(systemName: "arrow.right")
                                .font(.jazSystem(12, weight: .semibold))
                        }
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(JazTheme.bg))
                        .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(isSettled || pending)
                } else {
                    Button {
                        Task { await submitQuestions(questions) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark")
                                .font(.jazSystem(12, weight: .semibold))
                            Text(pending ? "Submitting" : "Submit")
                                .liveShimmer(active: pending, color: JazTheme.onPrimary)
                        }
                        .font(JazFont.ui(12, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 13)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(questionsComplete(questions) ? JazTheme.primary : JazTheme.surface3))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(pending ? "Submitting" : "Submit")
                    .disabled(!questionsComplete(questions) || isSettled || pending)
                    .opacity(isSettled ? 0 : 1)
                }
            }
        }
        .animation(.easeOut(duration: reduceMotion ? 0.01 : 0.16), value: questionIndex)
    }

    private func questionBody(_ question: ACPQuestion, questions: [ACPQuestion], index: Int) -> some View {
        let options = question.options ?? []
        let selected = answers[question.id]?.choices ?? []
        let showOther = question.isOther == true || options.isEmpty

        return VStack(alignment: .leading, spacing: 8) {
            if let header = question.header, !header.trimmed.isEmpty {
                Text(highlightedInlineText(
                    header,
                    font: JazFont.ui(11, weight: .medium),
                    color: JazTheme.ink3,
                    findHighlight: findHighlight
                ))
                    .textCase(.uppercase)
            }

            Text(highlightedInlineText(
                question.question,
                font: JazFont.ui(15, weight: .medium),
                color: JazTheme.ink,
                findHighlight: findHighlight
            ))
                .fixedSize(horizontal: false, vertical: true)

            if !options.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options, id: \.label) { option in
                        QuestionOptionRow(
                            option: option,
                            selected: selected.contains(option.label),
                            multiple: question.multiSelect == true,
                            disabled: isSettled || pending,
                            findHighlight: findHighlight
                        ) {
                            pickQuestionOption(option.label, questions: questions, index: index)
                        }
                    }
                }
                .padding(.top, 4)
            }

            if showOther {
                answerField(
                    question: question,
                    options: options,
                    isLast: index == questions.count - 1,
                    total: questions.count,
                    index: index
                )
                .padding(.top, options.isEmpty ? 4 : 0)
            }
        }
    }

    private var optionsView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let options = permission.options, !options.isEmpty {
                FlowLayout(spacing: 7) {
                    ForEach(options) { option in
                        PermissionOptionChip(
                            option: option,
                            selected: selectedPermissionID == option.id,
                            pending: pending && selectedOption == option.id,
                            disabled: isSettled || pending,
                            findHighlight: findHighlight
                        ) {
                            Task { await choose(option.id) }
                        }
                    }
                }
            }

            if !isSettled {
                HStack(alignment: .center, spacing: 8) {
                    TextField("Reply with details...", text: $text, axis: .vertical)
                        .font(JazFont.ui(12))
                        .textFieldStyle(.plain)
                        .lineLimit(1...3)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                                .fill(JazTheme.bg)
                        )
                        .frame(minHeight: 40)
                        .disabled(pending)

                    Button {
                        Task { await sendText() }
                    } label: {
                        Label("Reply", systemImage: "checkmark")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(text.trimmed.isEmpty || pending ? JazTheme.ink3 : JazTheme.ink)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 40)
                            .background(Capsule().fill(JazTheme.bg))
                            .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(text.trimmed.isEmpty || pending)
                }
            }
        }
    }

    private func questionsComplete(_ questions: [ACPQuestion]) -> Bool {
        questions.allSatisfy { answers[$0.id]?.values.isEmpty == false }
    }

    private func safeQuestionIndex(for questions: [ACPQuestion]) -> Int {
        min(max(questionIndex, 0), max(questions.count - 1, 0))
    }

    private func goToQuestion(_ index: Int, total: Int) {
        guard total > 0 else { return }
        let next = min(max(index, 0), total - 1)
        guard next != questionIndex else { return }
        questionDirection = next > questionIndex ? 1 : -1
        withAnimation(.easeOut(duration: reduceMotion ? 0.01 : 0.16)) {
            questionIndex = next
        }
    }

    private func pickQuestionOption(_ label: String, questions: [ACPQuestion], index: Int) {
        guard !isSettled, !pending, questions.indices.contains(index) else { return }
        let question = questions[index]
        if question.multiSelect == true {
            answers[question.id, default: QuestionAnswer()].toggle(label)
            return
        }
        answers[question.id] = QuestionAnswer(choices: [label])
        guard index < questions.count - 1 else { return }
        let delay = reduceMotion ? 0 : 0.14
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard questionIndex == index else { return }
            goToQuestion(index + 1, total: questions.count)
        }
    }

    @ViewBuilder
    private func answerField(question: ACPQuestion, options: [ACPQuestionOption], isLast: Bool, total: Int, index: Int) -> some View {
        let placeholder = options.isEmpty ? "Type your answer" : "Other answer"
        let binding = Binding<String>(
            get: { answers[question.id]?.other ?? "" },
            set: { value in
                if question.multiSelect != true { answers[question.id]?.choices = [] }
                answers[question.id, default: QuestionAnswer()].other = value
            }
        )

        Group {
            if question.isSecret == true {
                SecureField(placeholder, text: binding)
            } else {
                TextField(placeholder, text: binding)
            }
        }
        .font(JazFont.ui(12))
        .textFieldStyle(.plain)
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .disabled(isSettled || pending)
        .onSubmit {
            if isLast {
                let questions = permission.questions ?? []
                if questionsComplete(questions) {
                    Task { await submitQuestions(questions) }
                }
            } else {
                goToQuestion(index + 1, total: total)
            }
        }
    }

    private func choose(_ optionID: String) async {
        guard !isSettled, !pending else { return }
        pending = true
        selectedOption = optionID
        error = nil
        do {
            try await streams.answer(
                sessionID: event.sessionID,
                request: InteractiveResponseRequest(
                    requestID: permission.id,
                    optionID: optionID,
                    text: nil,
                    planRequested: nil,
                    parentVisible: nil,
                    answers: nil
                )
            )
        } catch {
            selectedOption = ""
            self.error = error.localizedDescription
        }
        pending = false
    }

    private func sendText() async {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty, !isSettled, !pending else { return }
        pending = true
        error = nil
        do {
            try await streams.answer(
                sessionID: event.sessionID,
                request: InteractiveResponseRequest(
                    requestID: permission.id,
                    optionID: nil,
                    text: trimmed,
                    planRequested: nil,
                    parentVisible: nil,
                    answers: nil
                )
            )
            localAnswered = true
            text = ""
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }

    private func submitQuestions(_ questions: [ACPQuestion]) async {
        guard !questions.isEmpty, questionsComplete(questions), !isSettled, !pending else { return }
        pending = true
        error = nil
        do {
            try await streams.answer(
                sessionID: event.sessionID,
                request: InteractiveResponseRequest(
                    requestID: permission.id,
                    optionID: nil,
                    text: nil,
                    planRequested: nil,
                    parentVisible: nil,
                    answers: Dictionary(
                        uniqueKeysWithValues: questions.map {
                            ($0.id, InteractiveAnswerValue(answers: answers[$0.id]?.values ?? []))
                        }
                    )
                )
            )
            localAnswered = true
            await onAnswered()
        } catch {
            self.error = error.localizedDescription
        }
        pending = false
    }
}

private struct PermissionLocationPill: View {
    var location: ACPPermissionLocation
    var onOpenFileReference: (FileReference) -> Void
    var findHighlight: TextFindHighlight?

    private var label: String {
        if let line = location.line {
            return "\(location.path):\(line)"
        }
        return location.path
    }

    private var reference: FileReference? {
        let path = location.path.trimmed
        guard !path.isEmpty else { return nil }
        return FileReference(path: path, line: location.line)
    }

    @ViewBuilder
    var body: some View {
        if let reference {
            Button {
                onOpenFileReference(reference)
            } label: {
                pillLabel(foreground: JazTheme.primaryStrong, fill: JazTheme.bg)
            }
            .buttonStyle(PressableButtonStyle())
            .frame(minHeight: 40)
            .contentShape(Rectangle())
            .accessibilityLabel("Open \(label)")
        } else {
            pillLabel(foreground: JazTheme.ink3, fill: JazTheme.bg)
        }
    }

    private func pillLabel(foreground: Color, fill: Color) -> some View {
        Text(highlightedInlineText(
            label,
            font: JazFont.mono(11),
            color: foreground,
            findHighlight: findHighlight
        ))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(JazTheme.borderDim, lineWidth: 0.5))
    }
}

private struct PermissionOptionChip: View {
    var option: ACPPermissionOption
    var selected: Bool
    var pending: Bool
    var disabled: Bool
    var findHighlight: TextFindHighlight?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: selected ? "checkmark.circle.fill" : iconName)
                    .font(.jazSystem(12, weight: .semibold))
                Text(highlightedInlineText(
                    option.name,
                    font: JazFont.ui(12, weight: .semibold),
                    color: selected ? JazTheme.primaryStrong : JazTheme.ink,
                    findHighlight: findHighlight
                ))
                    .lineLimit(1)
                    .liveShimmer(active: pending, color: selected ? JazTheme.primaryStrong : JazTheme.ink)
            }
            .foregroundStyle(selected ? JazTheme.primaryStrong : JazTheme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(Capsule().fill(selected ? JazTheme.primarySoft : JazTheme.bg))
            .overlay(Capsule().strokeBorder(selected ? JazTheme.primary : JazTheme.border, lineWidth: 0.5))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .opacity(disabled && !selected ? 0.6 : 1)
    }

    private var iconName: String {
        let normalized = SessionEventLogic.normalized(option.kind ?? option.name)
        if normalized.contains("reject") || normalized.contains("deny") || normalized.contains("cancel") {
            return "xmark"
        }
        return "checkmark"
    }
}

private struct QuestionOptionRow: View {
    var option: ACPQuestionOption
    var selected: Bool
    var multiple: Bool
    var disabled: Bool
    var findHighlight: TextFindHighlight?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: multiple ? (selected ? "checkmark.square.fill" : "square") : (selected ? "largecircle.fill.circle" : "circle"))
                    .font(.jazSystem(14, weight: .semibold))
                    .foregroundStyle(selected ? JazTheme.primary : JazTheme.ink3)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    Text(highlightedInlineText(
                        option.label,
                        font: JazFont.ui(12, weight: .semibold),
                        color: selected ? JazTheme.primaryStrong : JazTheme.ink,
                        findHighlight: findHighlight
                    ))
                        .fixedSize(horizontal: false, vertical: true)

                    if let description = option.description, !description.trimmed.isEmpty {
                        Text(highlightedInlineText(
                            description,
                            font: JazFont.ui(11),
                            color: JazTheme.ink3,
                            findHighlight: findHighlight
                        ))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .fill(selected ? JazTheme.primarySoft : JazTheme.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                    .strokeBorder(selected ? JazTheme.primary : JazTheme.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(option.label)
        .accessibilityHint(option.description ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .opacity(disabled && !selected ? 0.6 : 1)
    }
}

private struct QuestionDots: View {
    var questions: [ACPQuestion]
    var currentIndex: Int
    var answers: [String: QuestionAnswer]
    var onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 7) {
            ForEach(questions.indices, id: \.self) { index in
                let question = questions[index]
                let current = index == currentIndex
                let answered = answers[question.id]?.values.isEmpty == false
                Button {
                    onSelect(index)
                } label: {
                    Capsule()
                        .fill(current ? JazTheme.primary : (answered ? JazTheme.ink3 : JazTheme.border))
                        .frame(width: current ? 20 : 6, height: 6)
                        .frame(minWidth: 24, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Question \(index + 1)")
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }
}
