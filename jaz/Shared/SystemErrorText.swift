import Foundation

/// A system error as it should be reported: its message, domain and code, and
/// for audio errors the four-character code that names the refusal.
nonisolated enum SystemErrorText {
    static func describing(_ error: any Error) -> String {
        let error = error as NSError
        var detail = "\(error.domain) \(error.code)"
        let bytes = withUnsafeBytes(of: UInt32(truncatingIfNeeded: error.code).bigEndian, Array.init)
        if error.domain == NSOSStatusErrorDomain, bytes.allSatisfy({ (0x20...0x7E).contains($0) }) {
            detail += " '\(String(decoding: bytes, as: UTF8.self))'"
        }
        return "\(error.localizedDescription) (\(detail))"
    }
}
