import Foundation

/// The order each thread's loads began in. Two loads of a thread can answer
/// out of order, and the answer to the earlier request holds a transcript
/// the thread has moved past, so only one begun after the last shown is.
struct ThreadLoadOrder {
    private var begun: [String: Int] = [:]
    private var shown: [String: Int] = [:]

    /// Names a load of the thread that is about to ask the server.
    mutating func begin(_ id: String) -> Int {
        begun[id, default: 0] += 1
        return begun[id, default: 0]
    }

    /// Whether `load`'s answer is the newest yet for its thread, and so the
    /// one to show.
    mutating func isNewest(_ load: Int, of id: String) -> Bool {
        guard load > shown[id, default: 0] else { return false }
        shown[id] = load
        return true
    }
}
