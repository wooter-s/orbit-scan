import Foundation

/// 抽帧后、建模前的"拍摄体检"。拍得不合格时先告诉用户，避免白等十几分钟。
struct CaptureReport: Equatable {
    struct Item: Equatable {
        let title: String
        let value: String
        /// nil 表示合格；否则是改进建议。
        let problem: String?
    }

    let items: [Item]

    var hasProblems: Bool { items.contains { $0.problem != nil } }

    /// - Parameters:
    ///   - frameCount: 最终可用的照片张数。
    ///   - blurryRemoved: 因为模糊被剔除的张数。
    ///   - videoDuration: 视频时长（秒）。
    ///   - track: 应用内录制的转角轨迹，导入的视频为 nil。
    ///   - isHot: 手机是否过热（ProcessInfo.thermalState 为 serious 及以上）。
    init(frameCount: Int, blurryRemoved: Int, videoDuration: Double, track: MotionTrack?, isHot: Bool) {
        var items: [Item] = []

        items.append(Item(title: "可用照片", value: "\(frameCount) 张",
                          problem: frameCount < 40 ? "照片偏少，模型可能有缺口。建议拍得更慢、更久一些。" : nil))

        let total = frameCount + blurryRemoved
        let blurryRatio = total > 0 ? Double(blurryRemoved) / Double(total) : 0
        items.append(Item(title: "模糊画面", value: "\(blurryRemoved) 张（\(ScanFormatting.percent(blurryRatio))）",
                          problem: blurryRatio > 0.15 ? "模糊画面较多，走慢一点、光线亮一点会更清楚。" : nil))

        items.append(Item(title: "视频时长", value: ScanFormatting.duration(videoDuration),
                          problem: videoDuration < 20 ? "拍得太快了，建议绕一圈 20 秒以上。" : nil))

        if let track {
            let turned = track.totalRotation
            items.append(Item(title: "绕过的角度", value: String(format: "%.0f°（约 %.1f 圈）", turned, turned / 360),
                              problem: turned < 330 ? "还没绕满一圈，背面会缺失。" : nil))

            if track.duration > 0 {
                let speed = turned / track.duration
                items.append(Item(title: "平均转速", value: String(format: "%.0f°/秒", speed),
                                  problem: speed > 18 ? "转得偏快，画面容易糊。" : nil))
            }

            if let tilts = track.tilts, tilts.count == track.headings.count {
                let covered = Self.coveredBands(headings: track.headings, tilts: tilts)
                let names = ElevationBand.allCases.filter { covered.contains($0) }.map(\.title)
                let missing = [ElevationBand.level, .high].filter { !covered.contains($0) }
                items.append(Item(title: "拍摄高度", value: names.isEmpty ? "无" : names.joined(separator: "、"),
                                  problem: missing.isEmpty ? nil : "缺少\(missing.map(\.title).joined(separator: "和"))，顶部或侧面可能不完整。"))
            }
        }

        if isHot {
            items.append(Item(title: "手机温度", value: "偏高",
                              problem: "手机较热，建模会变慢甚至中断，建议先放凉一会儿。"))
        }
        self.items = items
    }

    /// 某一档高度上绕过的角度覆盖超过 80% 才算拍到。
    static func coveredBands(headings: [Double], tilts: [Double]) -> Set<ElevationBand> {
        var layered = LayeredCoverage()
        for i in headings.indices {
            layered.add(yawDegrees: headings[i], time: Double(i), downwardTilt: tilts[i])
        }
        return Set(ElevationBand.allCases.filter { layered.fraction(of: $0) >= 0.8 })
    }
}
