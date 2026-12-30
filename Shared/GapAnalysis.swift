import Foundation

/// 建模后找出"哪个角度没拍好"：把没能对齐（没算出相机位置）的照片，
/// 按它拍摄时绕到的方向和高度归类，告诉用户去哪儿补拍。
enum GapAnalysis {
    struct Frame: Equatable {
        let name: String
        let heading: Double?
        let tilt: Double?
        let segment: Int
    }

    struct Gap: Equatable {
        let segment: Int
        /// 扇区起止角度（相对这一段拍摄的起点，0～360）。
        let fromDegrees: Int
        let toDegrees: Int
        let band: ElevationBand?
        let count: Int

        var description: String {
            let where_ = "从起点绕到约 \(fromDegrees)°～\(toDegrees)° 处"
            let height = band.map { "的\($0.title)画面" } ?? "的画面"
            let prefix = segment > 0 ? "第 \(segment + 1) 段拍摄中，" : ""
            return "\(prefix)\(where_)\(height)有 \(count) 张没对上"
        }
    }

    /// - Parameters:
    ///   - frames: 所有照片及其拍摄位置。
    ///   - aligned: 重建算出了位置的照片文件名。
    ///   - sectorDegrees: 扇区大小。
    ///   - minimumCount: 一个扇区里至少几张没对上才报告。
    static func gaps(frames: [Frame], aligned: Set<String>, sectorDegrees: Double = 45, minimumCount: Int = 3) -> [Gap] {
        var buckets: [String: (segment: Int, sector: Int, band: ElevationBand?, count: Int)] = [:]
        for frame in frames where !aligned.contains(frame.name) {
            guard let heading = frame.heading else { continue }
            let wrapped = OrbitCoverage.normalized(heading)
            let sector = Int(wrapped / sectorDegrees)
            let band = frame.tilt.map(ElevationBand.init(downwardTilt:))
            let key = "\(frame.segment)-\(sector)-\(band?.rawValue ?? -1)"
            let existing = buckets[key]?.count ?? 0
            buckets[key] = (frame.segment, sector, band, existing + 1)
        }
        return buckets.values
            .filter { $0.count >= minimumCount }
            .sorted { ($0.count, -$0.segment, -$0.sector) > ($1.count, -$1.segment, -$1.sector) }
            .map { Gap(segment: $0.segment, fromDegrees: Int(Double($0.sector) * sectorDegrees),
                       toDegrees: Int(Double($0.sector + 1) * sectorDegrees), band: $0.band, count: $0.count) }
    }

    /// 没能对齐的照片占比。
    static func unalignedRatio(total: Int, aligned: Int) -> Double {
        total > 0 ? Double(total - min(aligned, total)) / Double(total) : 0
    }
}
