import CoreMotion
import CoreVideo
import Foundation
import ImageIO
import RealityKit

// 用法：
//   swift run -c release orbit-reconstruct <Images 目录> <输出.usdz 或 输出目录/>
//       [--detail full] [--sequential] [--no-mask] [--checkpoint <目录>]
//
// detail 可选 preview / reduced / medium / full / raw，默认 full。
// 输出路径以 .usdz 结尾生成 USDZ；否则当作目录，生成带贴图的 OBJ（OBJ + MTL + PNG）。
// 环拍建模抽出的视频帧（frame_0001.jpg…）会自动按顺序匹配，也可以手动加 --sequential。
// 照片旁边有 frame_0001.json（重力）/ frame_0001.depth（LiDAR 深度）时会一并使用：模型自动正立，带深度时是真实尺寸。
// --checkpoint 指定中间结果目录，中断后再次运行会接着算。

func usage() -> Never {
    print("""
    用法: orbit-reconstruct <Images 目录> <输出.usdz 或 输出目录/> [--detail preview|reduced|medium|full|raw] [--sequential] [--no-mask] [--checkpoint <目录>]
    """)
    exit(2)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { usage() }
let input = URL(fileURLWithPath: arguments.removeFirst(), isDirectory: true)
let outputPath = arguments.removeFirst()
let wantsOBJ = !outputPath.lowercased().hasSuffix(".usdz")
let output = URL(fileURLWithPath: outputPath, isDirectory: wantsOBJ)

var detail: PhotogrammetrySession.Request.Detail = .full
var configuration = PhotogrammetrySession.Configuration()
configuration.featureSensitivity = .normal
if FileManager.default.fileExists(atPath: input.appendingPathComponent("frame_0001.jpg").path) {
    configuration.sampleOrdering = .sequential
    configuration.featureSensitivity = .high
    print("检测到视频抽帧，按顺序匹配。")
}

while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    switch flag {
    case "--detail":
        guard !arguments.isEmpty else { usage() }
        switch arguments.removeFirst() {
        case "preview": detail = .preview
        case "reduced": detail = .reduced
        case "medium": detail = .medium
        case "full": detail = .full
        case "raw": detail = .raw
        default: usage()
        }
    case "--sequential":
        configuration.sampleOrdering = .sequential
        configuration.featureSensitivity = .high
    case "--no-mask":
        configuration.isObjectMaskingEnabled = false
    case "--checkpoint":
        guard !arguments.isEmpty else { usage() }
        let checkpoint = URL(fileURLWithPath: arguments.removeFirst(), isDirectory: true)
        try? FileManager.default.createDirectory(at: checkpoint, withIntermediateDirectories: true)
        configuration.checkpointDirectory = checkpoint
    default:
        usage()
    }
}

if wantsOBJ {
    try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
}

guard PhotogrammetrySession.isSupported else {
    print("这台 Mac 不支持 PhotogrammetrySession（需要 Apple 芯片，或带 4GB 以上显存的 AMD 显卡）。")
    exit(1)
}

// MARK: - 照片附加数据（和 App 里的 SampleSidecar 格式一致）

struct Sidecar: Decodable {
    var gravity: [Double]?
    var depthWidth: Int?
    var depthHeight: Int?
}

let imageFiles = ((try? FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)) ?? [])
    .filter { ["jpg", "jpeg", "heic", "png"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
let hasSidecars = imageFiles.contains {
    FileManager.default.fileExists(atPath: $0.deletingPathExtension().appendingPathExtension("json").path)
}

func pixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
    var buffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true,
                                       kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                                       kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]]
    guard CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height, kCVPixelFormatType_32BGRA,
                              attributes as CFDictionary, &buffer) == kCVReturnSuccess, let buffer else { return nil }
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

func depthBuffer(_ data: Data, width: Int, height: Int) -> CVPixelBuffer? {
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

func sample(_ index: Int) -> PhotogrammetrySample? {
    let url = imageFiles[index]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let buffer = pixelBuffer(image) else { return nil }
    var sample = PhotogrammetrySample(id: index, image: buffer)
    if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
        sample.metadata = properties
    }
    if let data = try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("json")),
       let sidecar = try? JSONDecoder().decode(Sidecar.self, from: data) {
        if let g = sidecar.gravity, g.count == 3 {
            sample.gravity = CMAcceleration(x: g[0], y: g[1], z: g[2])
        }
        if let width = sidecar.depthWidth, let height = sidecar.depthHeight,
           let depth = try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("depth")) {
            sample.depthDataMap = depthBuffer(depth, width: width, height: height)
        }
    }
    return sample
}

let session: PhotogrammetrySession
do {
    if hasSidecars {
        print("使用照片附加数据（重力 / 深度）。")
        session = try PhotogrammetrySession(input: imageFiles.indices.lazy.compactMap(sample), configuration: configuration)
    } else {
        session = try PhotogrammetrySession(input: input, configuration: configuration)
    }
} catch {
    print("无法读取照片目录：\(error.localizedDescription)")
    exit(1)
}

var skipped = 0
var invalidReasons: [String: Int] = [:]
var stitchingIncomplete = false

do {
    try session.process(requests: [.modelFile(url: output, detail: detail)])
    for try await message in session.outputs {
        switch message {
        case .requestProgress(_, let fraction):
            print(String(format: "\r进度 %5.1f%%", fraction * 100), terminator: "")
            fflush(stdout)
        case .requestComplete(_, .modelFile(let url)):
            print("\n已生成 \(url.path)")
        case .requestError(_, let error):
            print("\n重建失败：\(error.localizedDescription)")
            exit(1)
        case .skippedSample:
            skipped += 1
        case .invalidSample(_, let reason):
            skipped += 1
            invalidReasons[reason, default: 0] += 1
        case .stitchingIncomplete:
            stitchingIncomplete = true
        case .automaticDownsampling:
            print("\n内存不足，照片被自动缩小。")
        case .processingCancelled:
            exit(1)
        case .processingComplete:
            if skipped > 0 { print("有 \(skipped) 张照片没用上。") }
            for (reason, count) in invalidReasons.sorted(by: { $0.value > $1.value }) {
                print("  \(count) 张：\(reason)")
            }
            if stitchingIncomplete { print("部分照片没能拼接上，模型可能有缺口。") }
            exit(0)
        default:
            break
        }
    }
} catch {
    print("\n重建出错：\(error.localizedDescription)")
    exit(1)
}
