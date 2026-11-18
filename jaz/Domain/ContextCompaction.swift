import Foundation

/// An agent compacting its context mid-thread. Codex reports it as a
/// "Compact conversation" tool call and Claude as "Compacting..." text
/// followed by its outcome. The transcript shows either as one divider rather
/// than as another tool or a line of answer text.
nonisolated enum ContextCompaction: Hashable, Sendable {
    case running
    case completed
    case failed

    static func phase(of call: ACPToolCall) -> ContextCompaction? {
        guard call.title?.trimmed.caseInsensitiveCompare("Compact conversation") == .orderedSame else {
            return nil
        }
        switch call.status?.trimmed.lowercased() {
        case "completed":
            return .completed
        case "failed":
            return .failed
        default:
            return .running
        }
    }

    static func phase(ofText text: String) -> ContextCompaction? {
        let start = "Compacting..."
        var rest = text.trimmed
        let started = rest.hasPrefix(start)
        if started {
            rest = String(rest.dropFirst(start.count)).trimmed
        }
        if rest.isEmpty {
            return started ? .running : nil
        }
        if rest == "Compacting completed." {
            return .completed
        }
        if rest.hasPrefix("Compacting failed"), !rest.contains("\n") {
            return .failed
        }
        return nil
    }

    /// The compaction an event reports, if it reports one.
    static func phase(of event: SessionEvent) -> ContextCompaction? {
        switch event.type {
        case "acp_tool":
            return event.acp?.toolCalls?.first.flatMap(phase(of:))
        case "acp_message":
            return event.content.flatMap(phase(ofText:))
        default:
            return nil
        }
    }
}
