import Foundation

struct FuzzyMatch: Hashable, Sendable {
    var score: Double
    var indices: [Int]
}

enum FuzzyMatcher {
    private static let segmentBonus = 8.0
    private static let wordBonus = 4.0
    private static let consecutiveBonus = 6.0
    private static let gapPenalty = 0.5
    private static let gapPenaltyCap = 4.0

    static func match(query: String, candidate: String) -> FuzzyMatch? {
        if query.isEmpty {
            return FuzzyMatch(score: 0, indices: [])
        }
        let queryChars = Array(query.lowercased())
        let candidateLower = Array(candidate.lowercased())
        let candidateOriginal = Array(candidate)
        guard queryChars.count <= candidateLower.count else { return nil }

        var best: FuzzyMatch?
        var starts = 0
        for index in candidateLower.indices where candidateLower[index] == queryChars[0] {
            guard starts < 8 else { break }
            starts += 1
            guard let match = greedyMatch(query: queryChars, candidate: candidateLower, original: candidateOriginal, start: index) else {
                continue
            }
            if best == nil || match.score > (best?.score ?? 0) {
                best = match
            }
        }
        return best
    }

    private static func greedyMatch(query: [Character], candidate: [Character], original: [Character], start: Int) -> FuzzyMatch? {
        var indices = [start]
        var at = start + 1

        for queryIndex in 1..<query.count {
            guard let next = candidate[at...].firstIndex(of: query[queryIndex]) else {
                return nil
            }
            indices.append(next)
            at = next + 1
        }

        var score = 0.0
        for (matchIndex, candidateIndex) in indices.enumerated() {
            if candidateIndex == 0 || original[candidateIndex - 1] == "/" {
                score += segmentBonus
            } else if isWordBoundary(previous: original[candidateIndex - 1], current: original[candidateIndex]) {
                score += wordBonus
            }

            if matchIndex > 0 {
                let gap = candidateIndex - indices[matchIndex - 1] - 1
                if gap == 0 {
                    score += consecutiveBonus
                } else {
                    score -= min(Double(gap) * gapPenalty, gapPenaltyCap)
                }
            }
            score += 1
        }

        return FuzzyMatch(score: score, indices: indices)
    }

    private static func isWordBoundary(previous: Character, current: Character) -> Bool {
        previous == "-" ||
            previous == "_" ||
            previous == "." ||
            previous == " " ||
            (previous.isLowercaseOrNumber && current.isUppercase)
    }
}

private extension Character {
    var isUppercase: Bool {
        String(self).rangeOfCharacter(from: .uppercaseLetters) != nil
    }

    var isLowercaseOrNumber: Bool {
        String(self).rangeOfCharacter(from: .lowercaseLetters) != nil || isNumber
    }
}
