public struct FuzzyMatch: Sendable, Equatable {
    public let score: Int
    public let matchedIndices: [Int]

    public init(score: Int, matchedIndices: [Int]) {
        self.score = score
        self.matchedIndices = matchedIndices
    }
}

public enum FuzzyMatcher {
    private static let baseMatchScore = 10
    private static let startOfStringBonus = 20
    private static let wordBoundaryBonus = 15
    private static let consecutiveBonus = 15
    private static let gapPenalty = 1
    private static let excessLengthPenalty = 1

    public static func match(query: String, candidate: String) -> FuzzyMatch? {
        if query.isEmpty {
            return FuzzyMatch(score: 0, matchedIndices: [])
        }

        let qChars = query.map { $0.lowercased() }
        let cOrig = Array(candidate)
        let cLower = cOrig.map { $0.lowercased() }

        let qLen = qChars.count
        let cLen = cLower.count
        guard qLen <= cLen else { return nil }

        // Fast subsequence rejection before allocating DP tables.
        var qi = 0
        for ci in 0..<cLen where cLower[ci] == qChars[qi] {
            qi += 1
            if qi == qLen { break }
        }
        guard qi == qLen else { return nil }

        var positionBonus = [Int](repeating: 0, count: cLen)
        for j in 0..<cLen {
            if j == 0 {
                positionBonus[j] = startOfStringBonus
            } else if isBoundary(previous: cOrig[j - 1], current: cOrig[j]) {
                positionBonus[j] = wordBoundaryBonus
            }
        }

        let negInf = Int.min / 4
        var dp = [Int](repeating: negInf, count: qLen * cLen)
        var prevCol = [Int](repeating: -1, count: qLen * cLen)

        for j in 0..<cLen {
            if cLower[j] == qChars[0] {
                dp[j] = baseMatchScore + positionBonus[j] - (j * gapPenalty)
            }
        }

        for i in 1..<qLen {
            let prevRowOffset = (i - 1) * cLen
            let rowOffset = i * cLen

            // Track best non-consecutive predecessor score adjusted by column index
            // so `bestPrevScore - (j - 1) * gapPenalty` gives the optimal gap score in O(1).
            var bestPriorScore = negInf
            var bestPriorCol = -1

            for j in i..<cLen {
                let candidatePrevCol = j - 1
                if candidatePrevCol >= i - 1 {
                    let priorVal = dp[prevRowOffset + candidatePrevCol]
                    if priorVal > negInf {
                        let adjusted = priorVal + (candidatePrevCol * gapPenalty)
                        if adjusted > bestPriorScore {
                            bestPriorScore = adjusted
                            bestPriorCol = candidatePrevCol
                        }
                    }
                }

                guard cLower[j] == qChars[i] else { continue }

                var best = negInf
                var chosenPrev = -1

                let consecutivePrev = dp[prevRowOffset + (j - 1)]
                if consecutivePrev > negInf {
                    let score = consecutivePrev + baseMatchScore + consecutiveBonus + positionBonus[j]
                    best = score
                    chosenPrev = j - 1
                }

                if bestPriorCol >= 0 && bestPriorCol < j - 1 {
                    let gap = j - bestPriorCol - 1
                    let score = dp[prevRowOffset + bestPriorCol] + baseMatchScore + positionBonus[j] - (gap * gapPenalty)
                    if score > best {
                        best = score
                        chosenPrev = bestPriorCol
                    }
                }

                dp[rowOffset + j] = best
                prevCol[rowOffset + j] = chosenPrev
            }
        }

        let lastRowOffset = (qLen - 1) * cLen
        var bestFinalScore = negInf
        var bestEndCol = -1
        for j in (qLen - 1)..<cLen {
            let s = dp[lastRowOffset + j]
            if s > bestFinalScore {
                bestFinalScore = s
                bestEndCol = j
            }
        }

        guard bestEndCol >= 0 else { return nil }

        var indices = [Int](repeating: 0, count: qLen)
        var col = bestEndCol
        for i in stride(from: qLen - 1, through: 0, by: -1) {
            indices[i] = col
            col = prevCol[i * cLen + col]
        }

        let finalScore = bestFinalScore - ((cLen - qLen) * excessLengthPenalty)
        return FuzzyMatch(score: finalScore, matchedIndices: indices)
    }

    public static func filter(
        query: String,
        entries: [FileEntry]
    ) -> [(entry: FileEntry, match: FuzzyMatch)] {
        var results: [(entry: FileEntry, match: FuzzyMatch)] = []
        results.reserveCapacity(entries.count)

        for entry in entries {
            if let m = match(query: query, candidate: entry.name) {
                results.append((entry: entry, match: m))
            }
        }

        results.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            let lLower = lhs.entry.name.lowercased()
            let rLower = rhs.entry.name.lowercased()
            if lLower != rLower {
                return lLower < rLower
            }
            if lhs.entry.name != rhs.entry.name {
                return lhs.entry.name < rhs.entry.name
            }
            return lhs.entry.fullPath < rhs.entry.fullPath
        }

        return results
    }

    private static func isBoundary(previous: Character, current: Character) -> Bool {
        switch previous {
        case "_", "-", ".", "/", " ":
            return true
        default:
            return previous.isLowercase && current.isUppercase
        }
    }
}
