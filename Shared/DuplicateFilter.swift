import Foundation

/// 按时间抽帧（导入的视频、转台模式）时，拍摄者停顿的那几秒会抽出一串几乎一样的画面。
/// 用相邻已保留画面的平均像素差判断：差得太少就丢掉，最少保留 `minimumKept` 张。
enum DuplicateFilter {
    /// 两张同尺寸灰度缩略图的平均绝对差（0～255）。
    static func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var total = 0
        for i in a.indices { total += abs(Int(a[i]) - Int(b[i])) }
        return Double(total) / Double(a.count)
    }

    /// 返回要丢掉的下标。每张只和上一张保留下来的比。
    static func redundantIndices(thumbnails: [[UInt8]], threshold: Double = 3, minimumKept: Int = 20) -> [Int] {
        guard thumbnails.count > minimumKept else { return [] }
        var dropped: [Int] = []
        var lastKept = 0
        for i in 1..<thumbnails.count {
            if thumbnails.count - dropped.count <= minimumKept { break }
            if meanDifference(thumbnails[lastKept], thumbnails[i]) < threshold {
                dropped.append(i)
            } else {
                lastKept = i
            }
        }
        return dropped
    }
}
