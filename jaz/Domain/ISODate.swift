import Foundation
import os

nonisolated enum ISODate {
    private struct Formatters: @unchecked Sendable {
        let fractional: ISO8601DateFormatter
        let plain: ISO8601DateFormatter
    }

    private static let formatterLock = OSAllocatedUnfairLock<Formatters>(initialState: {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return Formatters(fractional: fractional, plain: plain)
    }())

    private enum RFC3339ParseResult {
        case parsed(Date)
        case invalidCalendarDate
        case unsupportedFormat
    }

    static func parse(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else {
            return nil
        }
        switch parseRFC3339Fast(value) {
        case let .parsed(date):
            return date
        case .invalidCalendarDate:
            return nil
        case .unsupportedFormat:
            return formatterLock.withLock { formatters in
                formatters.fractional.date(from: value) ?? formatters.plain.date(from: value)
            }
        }
    }

    /// A set time: Go writes an unset time as year 1, which counts as none.
    static func time(_ value: String?) -> Date? {
        parse(value).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    }

    static func format(_ date: Date) -> String {
        formatterLock.withLock { formatters in
            formatters.plain.string(from: date)
        }
    }

    /// The later of two timestamps: `candidate` unless `current` is known
    /// to be newer. Unparseable timestamps defer to `candidate`.
    static func later(_ current: String, _ candidate: String) -> String {
        guard let currentDate = parse(current),
              let candidateDate = parse(candidate)
        else {
            return candidate
        }
        return candidateDate >= currentDate ? candidate : current
    }

    static func formatFractional(_ date: Date = Date()) -> String {
        formatterLock.withLock { formatters in
            formatters.fractional.string(from: date)
        }
    }

    /// Zero-allocation, thread-safe RFC3339 parser covering Go / Postgres / JSON
    /// timestamps (`YYYY-MM-DDTHH:MM:SS[.fff...](Z|+HH:MM|-HH:MM)`).
    private static func parseRFC3339Fast(_ string: String) -> RFC3339ParseResult {
        let bytes = Array(string.utf8)
        let count = bytes.count
        guard count >= 20 else {
            return .unsupportedFormat
        }
        guard bytes[4] == 45, bytes[7] == 45,
              bytes[10] == 84 || bytes[10] == 116 || bytes[10] == 32,
              bytes[13] == 58, bytes[16] == 58
        else {
            return .unsupportedFormat
        }
        guard let year = parseDigits(bytes, start: 0, length: 4),
              let month = parseDigits(bytes, start: 5, length: 2),
              let day = parseDigits(bytes, start: 8, length: 2),
              let hour = parseDigits(bytes, start: 11, length: 2),
              let minute = parseDigits(bytes, start: 14, length: 2),
              let second = parseDigits(bytes, start: 17, length: 2)
        else {
            return .unsupportedFormat
        }
        guard (1...12).contains(month),
              (1...daysInMonth(year: year, month: month)).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...60).contains(second)
        else {
            return .invalidCalendarDate
        }

        var index = 19
        var fractionalSeconds = 0.0
        if index < count && bytes[index] == 46 {
            index += 1
            var digits = 0
            var fraction = 0
            var scale = 1.0
            while index < count {
                let byte = bytes[index]
                guard byte >= 48 && byte <= 57 else {
                    break
                }
                if digits < 9 {
                    fraction = fraction * 10 + Int(byte - 48)
                    scale *= 10.0
                    digits += 1
                }
                index += 1
            }
            guard digits > 0 else {
                return .unsupportedFormat
            }
            fractionalSeconds = Double(fraction) / scale
        }

        guard index < count else {
            return .unsupportedFormat
        }
        let tzOffsetSeconds: Int
        let tzByte = bytes[index]
        if tzByte == 90 || tzByte == 122 {
            guard index + 1 == count else {
                return .unsupportedFormat
            }
            tzOffsetSeconds = 0
        } else if tzByte == 43 || tzByte == 45 {
            guard index + 6 == count,
                  bytes[index + 3] == 58,
                  let tzHour = parseDigits(bytes, start: index + 1, length: 2),
                  let tzMinute = parseDigits(bytes, start: index + 4, length: 2),
                  (0...23).contains(tzHour),
                  (0...59).contains(tzMinute)
            else {
                return .unsupportedFormat
            }
            let sign = tzByte == 43 ? 1 : -1
            tzOffsetSeconds = sign * (tzHour * 3600 + tzMinute * 60)
        } else {
            return .unsupportedFormat
        }

        let days = daysSinceUnixEpoch(year: year, month: month, day: day)
        let wholeSeconds = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second) - Int64(tzOffsetSeconds)
        return .parsed(Date(timeIntervalSince1970: Double(wholeSeconds) + fractionalSeconds))
    }

    private static func parseDigits(_ bytes: [UInt8], start: Int, length: Int) -> Int? {
        var result = 0
        for offset in 0..<length {
            let byte = bytes[start + offset]
            guard byte >= 48 && byte <= 57 else {
                return nil
            }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    /// Howard Hinnant's civil-from-days inverse: exact Gregorian days since 1970-01-01.
    private static func daysSinceUnixEpoch(year: Int, month: Int, day: Int) -> Int64 {
        let adjustedYear = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yearOfEra = adjustedYear - era * 400
        let monthIndex = Int64(month + (month > 2 ? -3 : 9))
        let dayOfYear = (153 * monthIndex + 2) / 5 + Int64(day) - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
