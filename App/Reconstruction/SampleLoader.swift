import CoreMotion
import CoreVideo
import Foundation
import ImageIO
#if !targetEnvironment(simulator)
import RealityKit
#endif

/// 照片旁边有附加数据（重力、深度）时，不能直接把文件夹交给 PhotogrammetrySession，
/// 要逐张构造 PhotogrammetrySample。这里按需加载：重建会话迭代到哪张才读哪张，内存里不会同时放几百张图。
enum SampleLoader {
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "heic", "png"]

    static func imageFiles(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 文件夹里有没有附加数据。没有就直接用文件夹做输入（引导拍摄的 HEIC 自带重力和深度）。
    static func hasSidecars(in folder: URL) -> Bool {
        imageFiles(in: folder).contains { FileManager.default.fileExists(atPath: SampleSidecar.url(forImage: $0).path) }
    }

    #if !targetEnvironment(simulator)
    /// 懒加载的样本序列。样本 id 就是在 files 里的下标，重建结果里的位置可以按 id 找回文件名。
    static func samples(for files: [URL]) -> some Sequence<PhotogrammetrySample> {
        files.indices.lazy.compactMap { index in
            loadSample(id: index, url: files[index])
        }
    }

    static func loadSample(id: Int, url: URL) -> PhotogrammetrySample? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let buffer = pixelBuffer(from: image) else { return nil }
        var sample = PhotogrammetrySample(id: id, image: buffer)
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            sample.metadata = properties
        }
        if let sidecar = SampleSidecar.load(forImage: url) {
            if let g = sidecar.gravity, g.count == 3 {
                sample.gravity = CMAcceleration(x: g[0], y: g[1], z: g[2])
            }
            if let width = sidecar.depthWidth, let height = sidecar.depthHeight,
               let data = try? Data(contentsOf: SampleSidecar.depthURL(forImage: url)) {
                sample.depthDataMap = depthBuffer(from: data, width: width, height: height)
            }
        }
        return sample
    }
    #endif

    /// CGImage → 32BGRA 像素缓冲。
    static func pixelBuffer(from image: CGImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    /// 按行存的 Float32 深度（米）→ DepthFloat32 像素缓冲。
    static func depthBuffer(from data: Data, width: Int, height: Int) -> CVPixelBuffer? {
        guard data.count >= width * height * 4 else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_DepthFloat32, nil, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        data.withUnsafeBytes { raw in
            for row in 0..<height {
                memcpy(base + row * rowBytes, raw.baseAddress! + row * width * 4, width * 4)
            }
        }
        return buffer
    }

    /// DepthFloat32 像素缓冲 → 按行存的 Float32 数据，ARKit 采集时保存用。
    static func depthData(from buffer: CVPixelBuffer) -> (data: Data, width: Int, height: Int)? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            for row in 0..<height {
                memcpy(raw.baseAddress! + row * width * 4, base + row * rowBytes, width * 4)
            }
        }
        return (data, width, height)
    }
}
