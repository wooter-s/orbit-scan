import Foundation

enum FrameSelection {
    /// 从 `count` 张里均匀挑出不超过 `limit` 张的下标（升序，包含首尾）。
    /// 引导拍摄超过本机上限时用它从每一圈里都挑一些，而不是只留前面几圈。
    static func evenlySpacedIndices(count: Int, limit: Int) -> [Int] {
        guard count > 0, limit > 0 else { return [] }
        guard count > limit else { return Array(0..<count) }
        if limit == 1 { return [0] }
        var result: [Int] = []
        for i in 0..<limit {
            let index = Int((Double(i) * Double(count - 1) / Double(limit - 1)).rounded())
            if result.last != index { result.append(index) }
        }
        return result
    }

    /// 找出明显比前后邻居模糊的帧：清晰度低于邻近帧中位数 `ratio` 倍的算模糊。
    /// 最多剔除到只剩 `minimumKept` 张为止，优先剔除最糊的。
    static func blurryOutliers(scores: [Double], ratio: Double = 0.4, radius: Int = 3, minimumKept: Int = 20) -> [Int] {
        guard scores.count > minimumKept else { return [] }
        var candidates: [(index: Int, relative: Double)] = []
        for i in scores.indices {
            let lower = max(0, i - radius)
            let upper = min(scores.count - 1, i + radius)
            let neighbours = (lower...upper).filter { $0 != i }.map { scores[$0] }.sorted()
            guard !neighbours.isEmpty else { continue }
            let median = neighbours[neighbours.count / 2]
            guard median > 0 else { continue }
            let relative = scores[i] / median
            if relative < ratio { candidates.append((i, relative)) }
        }
        let allowed = scores.count - minimumKept
        return candidates
            .sorted { $0.relative < $1.relative }
            .prefix(allowed)
            .map(\.index)
            .sorted()
    }
}
