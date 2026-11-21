import Foundation

enum RelativeTime {
    static func string(from value: String?, suffix: Bool = false) -> String {
        guard let date = ISODate.parse(value) else { return "" }
        return string(from: date, suffix: suffix)
    }

    static func string(from date: Date, suffix: Bool = false) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "now" }
        // "ago" reads naturally for elapsed durations but not for "now" or an
        // absolute calendar date, so it only trails the relative units.
        let ago = suffix ? " ago" : ""
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m\(ago)" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h\(ago)" }
        let days = hours / 24
        if days < 7 { return "\(days)d\(ago)" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

extension String {
    nonisolated var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
