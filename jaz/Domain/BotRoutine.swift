import Foundation

// A bot's routines are the loops it owns. The wording mirrors the desktop's
// `components/loops/schedule.ts` so both apps describe a routine alike.

nonisolated struct BotRoutine: Codable, Identifiable, Hashable, Sendable {
    struct Schedule: Codable, Hashable, Sendable {
        var kind: String?
        var expr: String
        var everySeconds: Int?
        var timezone: String?

        enum CodingKeys: String, CodingKey {
            case kind
            case expr
            case everySeconds = "every_seconds"
            case timezone
        }

        init(kind: String? = nil, expr: String, everySeconds: Int? = nil, timezone: String? = nil) {
            self.kind = kind
            self.expr = expr
            self.everySeconds = everySeconds
            self.timezone = timezone
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decodeIfPresent(String.self, forKey: .kind)
            expr = try container.decodeIfPresent(String.self, forKey: .expr) ?? ""
            everySeconds = try container.decodeIfPresent(Int.self, forKey: .everySeconds)
            timezone = try container.decodeIfPresent(String.self, forKey: .timezone)
        }
    }

    struct Trigger: Codable, Hashable, Sendable {
        var kind: String
        var from: String?
        var subject: String?

        enum CodingKeys: String, CodingKey {
            case kind
            case from
            case subject
        }

        init(kind: String, from: String? = nil, subject: String? = nil) {
            self.kind = kind
            self.from = from
            self.subject = subject
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
            from = try container.decodeIfPresent(String.self, forKey: .from)
            subject = try container.decodeIfPresent(String.self, forKey: .subject)
        }
    }

    var id: String
    var name: String
    var prompt: String?
    var status: String
    var schedule: Schedule?
    var trigger: Trigger?
    /// "catch_up" makes up for runs missed while Jaz was not running.
    var whenMissed: String?
    /// "main" runs in the bot's own chat, "child" in a side chat of its own.
    var thread: String?
    var nextRunAt: String?
    var lastRunStatus: RunStatus?
    /// Why scheduled runs wait, as when Jaz could not check the runs it left
    /// open when it last stopped.
    var blocked: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case prompt
        case status
        case schedule
        case trigger
        case whenMissed = "when_missed"
        case thread
        case nextRunAt = "next_run_at"
        case lastRunStatus = "last_run_status"
        case blocked
    }

    init(
        id: String,
        name: String,
        prompt: String? = nil,
        status: String = "active",
        schedule: Schedule? = nil,
        trigger: Trigger? = nil,
        whenMissed: String? = nil,
        thread: String? = nil,
        nextRunAt: String? = nil,
        lastRunStatus: RunStatus? = nil,
        blocked: String? = nil
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.status = status
        self.schedule = schedule
        self.trigger = trigger?.kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : trigger
        self.whenMissed = whenMissed
        self.thread = thread
        self.nextRunAt = nextRunAt
        self.lastRunStatus = lastRunStatus
        self.blocked = blocked
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Routine"
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "active"
        schedule = try? container.decodeIfPresent(Schedule.self, forKey: .schedule)
        let decodedTrigger = try? container.decodeIfPresent(Trigger.self, forKey: .trigger)
        trigger = decodedTrigger?.kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? decodedTrigger : nil
        whenMissed = try container.decodeIfPresent(String.self, forKey: .whenMissed)
        thread = try container.decodeIfPresent(String.self, forKey: .thread)
        nextRunAt = try container.decodeIfPresent(String.self, forKey: .nextRunAt)
        lastRunStatus = try? container.decodeIfPresent(RunStatus.self, forKey: .lastRunStatus)
        blocked = try container.decodeIfPresent(String.self, forKey: .blocked)
    }

    var isPaused: Bool {
        status == "paused"
    }

    var catchesUp: Bool {
        whenMissed == "catch_up"
    }

    var isWebhook: Bool {
        trigger?.kind.lowercased() == "webhook"
    }

    func webhookURL(baseURL: String, isCloud: Bool) -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encodedID = id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        ) ?? id
        if isCloud {
            return "\(base)/v1/loops/\(encodedID)/webhook"
        }
        return "\(base)/v1/hooks/\(encodedID)"
    }

    /// When it runs: on what triggers it, or on its schedule; empty when the
    /// schedule is too irregular to say briefly.
    var timing: String {
        if let trigger, !trigger.kind.isEmpty {
            if isWebhook {
                return "Webhook"
            }
            let sources = ["gmail": "Gmail", "whatsapp": "WhatsApp", "telegram": "Telegram", "slack": "Slack"]
            let source = sources[trigger.kind] ?? trigger.kind
            let from = trigger.from.map { " from \($0)" } ?? ""
            let place = trigger.kind == "slack" ? (trigger.subject.map { " in \($0)" } ?? "") : ""
            return "New \(source)\(from)\(place)"
        }
        if !isPaused, let seconds = schedule?.everySeconds, seconds > 0 {
            if seconds % 3600 == 0 {
                let hours = seconds / 3600
                return hours == 1 ? "Every hour" : "Every \(hours) hours"
            }
            if seconds % 60 == 0 {
                let minutes = seconds / 60
                return minutes == 1 ? "Every minute" : "Every \(minutes) minutes"
            }
            return "Every \(seconds) seconds"
        }
        return RoutineSchedule.compact(schedule?.expr ?? "", paused: isPaused)
    }

    /// When it runs, and whether it makes up for missed runs.
    var when: String {
        isWebhook || !catchesUp ? timing : timing + " · catches up if missed"
    }

    var cadence: RoutineCadence {
        if let trigger, !trigger.kind.isEmpty {
            return .onArrival
        }
        let fields = (schedule?.expr ?? "").split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard fields.count == 5, fields[2] == "*", fields[3] == "*" else { return .other }
        let hour = fields[1]
        let dow = fields[4]
        if hour.range(of: #"^\d+(,\d+)*$"#, options: .regularExpression) == nil {
            return .throughTheDay
        }
        if dow == "*" {
            return .daily
        }
        if dow == "1-5" {
            return .weekdays
        }
        return dow.range(of: #"^[0-6]$"#, options: .regularExpression) != nil ? .weekly : .other
    }
}

/// How a routine run stands, as the loop service says it.
nonisolated enum RunStatus: String, Codable, Sendable {
    case starting
    case running
    case ok
    case error
    case cancelled
    case skipped
    /// A status this app does not know.
    case other

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "completed":
            self = .ok
        case "failed":
            self = .error
        case "canceled", "interrupted":
            self = .cancelled
        default:
            self = RunStatus(rawValue: normalized) ?? .other
        }
    }

    var label: String {
        switch self {
        case .starting: "Queued"
        case .running: "Running"
        case .ok: "Ran"
        case .error: "Failed"
        case .cancelled: "Stopped"
        case .skipped: "Skipped"
        case .other: ""
        }
    }

    /// Queued or running.
    var isActive: Bool {
        self == .starting || self == .running
    }
}

/// How often a routine runs, in the order its list shows them.
nonisolated enum RoutineCadence: CaseIterable, Sendable {
    case throughTheDay
    case daily
    case weekdays
    case weekly
    case onArrival
    case other
}

nonisolated enum RoutineSchedule {
    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// A short label for when a cron schedule runs, such as "Every 2 hours" or
    /// "Weekdays · 9:00 AM", or "" when it is too irregular to say briefly.
    static func compact(_ expr: String, paused: Bool) -> String {
        if paused {
            return "Manual"
        }
        let fields = expr.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard fields.count == 5, fields[2] == "*", fields[3] == "*" else { return "" }
        let dow = fields[4]
        let days: String?
        if dow == "*" {
            days = ""
        } else if dow == "1-5" {
            days = "Weekdays"
        } else if let day = Int(dow), (0...6).contains(day) {
            days = "\(weekdays[day])s"
        } else {
            days = nil
        }
        guard let days, let often = frequency(minute: fields[0], hour: fields[1]) else { return "" }
        return [days.isEmpty ? (often.daily ? "Daily" : "") : days, often.text]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private static func frequency(minute: String, hour: String) -> (text: String, daily: Bool)? {
        if hour == "*" {
            if minute == "0" {
                return ("Hourly", false)
            }
            if let step = match(#"^\*/(\d+)$"#, minute)?.first {
                return (every(step, "minute"), false)
            }
            return nil
        }
        guard minute.range(of: #"^\d+$"#, options: .regularExpression) != nil else { return nil }
        if hour.range(of: #"^\d+(,\d+)*$"#, options: .regularExpression) != nil {
            let times = hour.split(separator: ",").map { clock(hour: Int($0) ?? 0, minute: Int(minute) ?? 0) }
            return (times.joined(separator: ", "), true)
        }
        guard let repeat_ = match(#"^(?:\*|(\d+)-(\d+))(?:/(\d+))?$"#, hour) else { return nil }
        let from = repeat_[0]
        let to = repeat_[1]
        let step = repeat_[2]
        let text = step.isEmpty ? "Hourly" : every(step, "hour")
        if from.isEmpty {
            return (text, false)
        }
        return ("\(text), \(hourLabel(from))–\(hourLabel(to))", false)
    }

    private static func every(_ count: String, _ unit: String) -> String {
        count == "1" ? "Every \(unit)" : "Every \(count) \(unit)s"
    }

    private static func hourLabel(_ hour: String) -> String {
        let value = Int(hour) ?? 0
        return "\(value % 12 == 0 ? 12 : value % 12) \(value < 12 ? "AM" : "PM")"
    }

    private static func clock(hour: Int, minute: Int) -> String {
        "\(hour % 12 == 0 ? 12 : hour % 12):\(String(format: "%02d", minute)) \(hour < 12 ? "AM" : "PM")"
    }

    /// The capture groups of a whole-string match, absent groups as "".
    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let result = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<result.numberOfRanges).map { index in
            Range(result.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

nonisolated struct BotRoutinesResponse: Decodable, Sendable {
    var loops: [BotRoutine]?
}

nonisolated struct RoutineStatusRequest: Encodable, Sendable {
    var status: String
}

/// One run of a routine.
nonisolated struct RoutineRun: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var threadID: String?
    var scheduledFor: String?
    var startedAt: String?
    var finishedAt: String?
    var status: RunStatus
    var error: String?

    enum CodingKeys: String, CodingKey {
        case id
        case threadID = "thread_id"
        case scheduledFor = "scheduled_for"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case status
        case error
    }

    init(
        id: String,
        threadID: String? = nil,
        scheduledFor: String? = nil,
        startedAt: String? = nil,
        finishedAt: String? = nil,
        status: RunStatus,
        error: String? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.scheduledFor = scheduledFor
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID)
        scheduledFor = try container.decodeIfPresent(String.self, forKey: .scheduledFor)
        startedAt = try container.decodeIfPresent(String.self, forKey: .startedAt)
        finishedAt = try container.decodeIfPresent(String.self, forKey: .finishedAt)
        status = (try? container.decodeIfPresent(RunStatus.self, forKey: .status)) ?? .other
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }

    /// When it ran: finished, else started, else scheduled.
    var date: Date? {
        [finishedAt, startedAt, scheduledFor].lazy.compactMap(ISODate.time).first
    }
}

nonisolated struct RoutineDetailResponse: Decodable, Sendable {
    var runs: [RoutineRun]?
}
