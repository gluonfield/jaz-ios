import Foundation

/// A system error as it should be reported: its message, domain and code, and
/// for audio errors the four-character code that names the refusal.
nonisolated enum SystemErrorText {
    static func audioStatus(_ status: Int32) -> String {
        let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian, Array.init)
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return "\(status)" }
        return "\(status) '\(String(decoding: bytes, as: UTF8.self))'"
    }

    static func describing(_ error: any Error) -> String {
        let error = error as NSError
        let code = error.domain == NSOSStatusErrorDomain ? audioStatus(Int32(truncatingIfNeeded: error.code)) : "\(error.code)"
        let detail = "\(error.domain) \(code)"
        return "\(error.localizedDescription) (\(detail))"
    }
}
