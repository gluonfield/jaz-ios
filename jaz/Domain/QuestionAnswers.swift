/// An ask_user form belongs to one permission. Free text replaces a
/// single choice, but is an additional answer in a multi-select question.
struct QuestionAnswers {
    private var choices: [String: [String]] = [:]
    private var typed: [String: String] = [:]

    subscript(text question: ACPQuestion) -> String {
        get { typed[question.id] ?? "" }
        set {
            if question.multiSelect != true { choices[question.id] = nil }
            typed[question.id] = newValue
        }
    }

    func selected(_ label: String, for question: ACPQuestion) -> Bool {
        choices[question.id]?.contains(label) == true
    }

    mutating func pick(_ label: String, for question: ACPQuestion) {
        let id = question.id
        if question.multiSelect != true {
            choices[id] = [label]
            typed[id] = nil
        } else if let index = choices[id]?.firstIndex(of: label) {
            choices[id]?.remove(at: index)
        } else {
            choices[id, default: []].append(label)
        }
    }

    func hasAnswer(_ question: ACPQuestion) -> Bool {
        choices[question.id]?.isEmpty == false || !self[text: question].trimmed.isEmpty
    }

    func response(to permission: ACPPermission) -> InteractiveResponseRequest? {
        guard let questions = permission.questions, !questions.isEmpty else { return nil }
        var answers: [String: InteractiveAnswerValue] = [:]
        for question in questions {
            guard hasAnswer(question) else { return nil }
            var values = choices[question.id] ?? []
            if let other = self[text: question].trimmed.nilIfEmpty, !values.contains(other) {
                values.append(other)
            }
            answers[question.id] = InteractiveAnswerValue(answers: values)
        }
        return InteractiveResponseRequest(requestID: permission.id, answers: answers)
    }
}
