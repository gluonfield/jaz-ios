import Foundation

struct UsageSummary {
    var input: Int
    var output: Int
    var cached: Int
    var cacheWrite: Int
    var reasoning: Int
    var total: Int
    var context: Int
    var contextWindow: Int

    init(usage: Usage) {
        input = usage.inputTokens ?? 0
        output = usage.outputTokens ?? 0
        cached = usage.cachedInputTokens ?? 0
        cacheWrite = usage.cachedWriteTokens ?? 0
        reasoning = usage.reasoningOutputTokens ?? 0
        total = usage.totalTokens ?? input + output
        context = usage.contextTokens ?? 0
        contextWindow = usage.contextWindowTokens ?? 0
    }

    static func hasData(_ usage: Usage) -> Bool {
        let summary = UsageSummary(usage: usage)
        return summary.input + summary.output + summary.cached + summary.cacheWrite + summary.reasoning + summary.total + summary.context > 0
    }

    var uncachedInput: Int {
        max(0, input - cached - cacheWrite)
    }

    var contextPercent: Double? {
        guard context > 0, contextWindow > 0 else {
            return nil
        }
        return min(1, Double(context) / Double(contextWindow))
    }
}
