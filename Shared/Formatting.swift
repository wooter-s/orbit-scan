import Foundation

enum ScanFormatting {
    /// 把预计剩余秒数格式化成"约 3 分钟"之类的中文短语。
    static func remaining(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        if seconds < 60 { return "不到 1 分钟" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "约 \(minutes) 分钟" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "约 \(hours) 小时" : "约 \(hours) 小时 \(rest) 分钟"
    }

    static func percent(_ fraction: Double) -> String {
        let clamped = min(max(fraction, 0), 1)
        return "\(Int((clamped * 100).rounded(.down)))%"
    }
}

extension ScanFormatting {
    /// 大数字用"万"表示：48213 → "4.8 万"，900 → "900"。
    static func count(_ value: Int) -> String {
        guard value >= 10_000 else { return "\(value)" }
        let wan = Double(value) / 10_000
        return wan >= 100 ? "\(Int(wan.rounded())) 万" : String(format: "%.1f 万", wan)
    }
}

extension ScanFormatting {
    /// 秒数格式化成"1 分 05 秒"或"42 秒"。
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return total >= 60 ? String(format: "%d 分 %02d 秒", total / 60, total % 60) : "\(total) 秒"
    }
}
