import Foundation

/// 用拉普拉斯算子的方差估计清晰度：边缘越锐利，方差越大。
/// 输入是按行存储的 8 位灰度像素，通常先缩到 256 像素宽再算，足够区分糊帧。
enum Sharpness {
    static func laplacianVariance(pixels: [UInt8], width: Int, height: Int) -> Double {
        guard width >= 3, height >= 3, pixels.count >= width * height else { return 0 }
        var sum = 0.0
        var sumSquares = 0.0
        var n = 0.0
        for y in 1..<(height - 1) {
            let row = y * width
            for x in 1..<(width - 1) {
                let i = row + x
                let center = Int(pixels[i]) * 4
                let neighbours = Int(pixels[i - 1]) + Int(pixels[i + 1]) + Int(pixels[i - width]) + Int(pixels[i + width])
                let value = Double(neighbours - center)
                sum += value
                sumSquares += value * value
                n += 1
            }
        }
        let mean = sum / n
        return max(0, sumSquares / n - mean * mean)
    }
}
