import Foundation

/// A span of time said briefly: seconds, then minutes, then hours, as the
/// desktop's `formatDuration`.
enum ElapsedTime {
    static func compact(_ interval: TimeInterval) -> String {
        let seconds = max(1, Int(interval))
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        return "\(minutes / 60)h"
    }
}
