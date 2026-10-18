import Foundation

/// Works now, then again every `seconds`, until the task is cancelled. A
/// view that wants another pace restarts the task, as with `.task(id:)`.
func repeatUntilCancelled(every seconds: Double, _ work: () async -> Void) async {
    while !Task.isCancelled {
        await work()
        do {
            try await Task.sleep(for: .seconds(seconds))
        } catch {
            return
        }
    }
}
