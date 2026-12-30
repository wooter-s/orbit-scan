import ARKit
import CoreImage
import ImageIO
import Observation
import UniformTypeIdentifiers

/// 用 ARKit 采集关键帧。和录视频相比：
/// - 知道相机在空间里的真实位置，能按"绕物体的方位角 + 高度"统计覆盖，还能提示离物体太远或太近；
/// - 每张照片带重力方向；带 LiDAR 的机型还带深度图，重建出的模型是真实尺寸；
/// - 直接存关键帧，不走视频编解码，没有压缩损失。
@MainActor
@Observable
final class ARCaptureModel: NSObject {
    enum State: Equatable {
        case preparing, aiming, capturing, saving, finished
        case failed(String)
    }

    private(set) var state: State = .preparing
    private(set) var coverage = LayeredCoverage()
    private(set) var keyframeCount = 0
    /// 相机到物体中心的距离（米）。
    private(set) var distance: Double?
    private(set) var trackingNormal = false
    private(set) var hasDepth = false

    @ObservationIgnored let session = ARSession()
    @ObservationIgnored private let folder: ScanFolder
    @ObservationIgnored private let segment: Int
    @ObservationIgnored private var nextIndex: Int
    @ObservationIgnored private let maxKeyframes: Int
    /// 照片最长边上限（本机重建的尺寸限制），0 表示保持原尺寸。
    @ObservationIgnored private let maxDimension: CGFloat
    @ObservationIgnored private var center: SIMD3<Float>?
    @ObservationIgnored private var lastSavedDirection: SIMD3<Float>?
    @ObservationIgnored private var startTime: TimeInterval?
    @ObservationIgnored private var heading = 0.0
    @ObservationIgnored private var lastAzimuth: Double?
    @ObservationIgnored private var track = MotionTrack()
    @ObservationIgnored private var pendingWrites = 0
    @ObservationIgnored private let writeQueue = DispatchQueue(label: "orbitscan.ar-write")
    @ObservationIgnored private let writeGroup = DispatchGroup()
    @ObservationIgnored private let ciContext = CIContext()
    @ObservationIgnored private var isShutDown = false

    /// 两张关键帧之间相机方向至少变化这么多度。
    static let keyframeAngle: Float = 3.5

    init(folder: ScanFolder, segment: Int, startIndex: Int, maxKeyframes: Int, maxDimension: CGFloat) {
        self.folder = folder
        self.segment = segment
        self.nextIndex = startIndex
        self.maxKeyframes = maxKeyframes
        self.maxDimension = maxDimension
        super.init()
    }

    static var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    func start() {
        guard Self.isSupported else {
            state = .failed("这台设备不支持 ARKit 世界跟踪。")
            return
        }
        let configuration = ARWorldTrackingConfiguration()
        if let format = ARWorldTrackingConfiguration.recommendedVideoFormatFor4KResolution {
            configuration.videoFormat = format
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
            hasDepth = true
        }
        configuration.planeDetection = [.horizontal]
        session.delegate = self
        session.run(configuration)
        try? FileManager.default.createDirectory(at: folder.imagesURL, withIntermediateDirectories: true)
        state = .aiming
    }

    /// 对准物体后开始：从画面中心向外找物体表面，作为环绕的中心。
    func beginCapture() {
        guard state == .aiming, let frame = session.currentFrame else { return }
        let query = frame.raycastQuery(from: CGPoint(x: 0.5, y: 0.5), allowing: .estimatedPlane, alignment: .any)
        if let hit = session.raycast(query).first {
            let p = hit.worldTransform.columns.3
            center = SIMD3(p.x, p.y, p.z)
        } else {
            // 找不到表面时取相机前方 40 厘米。
            let transform = frame.camera.transform
            let position = SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
            let forward = -SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
            center = position + simd_normalize(forward) * 0.4
        }
        coverage.reset()
        track = MotionTrack()
        heading = 0
        lastAzimuth = nil
        lastSavedDirection = nil
        startTime = frame.timestamp
        state = .capturing
    }

    /// 结束采集：等最后几张写完，保存转角轨迹。
    func finish(completion: @escaping (Int) -> Void) {
        guard state == .capturing else { return }
        state = .saving
        let count = keyframeCount
        let track = self.track
        let motionURL = folder.motionURL(segment: segment)
        let group = writeGroup
        Task { @MainActor [weak self] in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                group.notify(queue: .main) { continuation.resume() }
            }
            if let data = try? JSONEncoder().encode(track) {
                try? data.write(to: motionURL, options: .atomic)
            }
            self?.session.pause()
            self?.state = .finished
            completion(count)
        }
    }

    func shutdown() {
        isShutDown = true
        session.pause()
    }

    // MARK: - 每帧处理

    fileprivate func process(_ frame: ARFrame) {
        trackingNormal = frame.camera.trackingState == .normal
        guard state == .capturing, let center, !isShutDown else { return }
        let transform = frame.camera.transform
        let position = SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
        let offset = position - center
        let horizontal = (Double(offset.x) * Double(offset.x) + Double(offset.z) * Double(offset.z)).squareRoot()
        distance = Double(simd_length(offset))

        // 方位角展开成连续的累计转角；仰角即相机在物体上方的角度，也就是俯视角。
        let azimuth = atan2(Double(offset.x), Double(offset.z)) * 180 / .pi
        if let lastAzimuth {
            heading += OrbitCoverage.shortestDelta(from: lastAzimuth, to: azimuth)
        }
        lastAzimuth = azimuth
        let elevation = atan2(Double(offset.y), horizontal) * 180 / .pi
        let time = frame.timestamp - (startTime ?? frame.timestamp)
        coverage.add(yawDegrees: heading, time: frame.timestamp, downwardTilt: elevation)

        // 重力在相机坐标系里：ARKit 世界坐标 y 轴朝上，转到相机坐标（x 右、y 上、z 指向屏幕外）。
        let rotation = simd_float3x3(SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
                                     SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
                                     SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))
        let gravity = rotation.transpose * SIMD3<Float>(0, -1, 0)
        let gravityArray = [Double(gravity.x), Double(gravity.y), Double(gravity.z)]
        track.append(time: time, heading: heading, downwardTilt: elevation, gravity: gravityArray)

        // 选关键帧：跟踪正常、转得不快、方向比上一张变化够大、还没超过上限、写入不积压。
        guard trackingNormal, !coverage.overall.isMovingTooFast, keyframeCount < maxKeyframes, pendingWrites < 3 else { return }
        let direction = simd_normalize(offset)
        if let last = lastSavedDirection {
            let cosine = max(-1, min(1, simd_dot(direction, last)))
            guard acos(cosine) * 180 / .pi >= Self.keyframeAngle else { return }
        }
        lastSavedDirection = direction
        save(frame, gravity: gravityArray, heading: heading, tilt: elevation)
    }

    private func save(_ frame: ARFrame, gravity: [Double], heading: Double, tilt: Double) {
        let url = folder.imagesURL.appendingPathComponent(ScanFolder.frameFileName(index: nextIndex))
        nextIndex += 1
        keyframeCount += 1
        pendingWrites += 1

        // 35mm 等效焦距：fx（像素）/ 图像宽度 × 36mm。
        let resolution = frame.camera.imageResolution
        let fx = Double(frame.camera.intrinsics.columns.0.x)
        let focal35 = resolution.width > 0 ? fx / Double(resolution.width) * 36 : nil
        var image = CIImage(cvPixelBuffer: frame.capturedImage)
        let longest = max(image.extent.width, image.extent.height)
        if maxDimension > 0, longest > maxDimension {
            let scale = maxDimension / longest
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let depth = frame.sceneDepth.flatMap { SampleLoader.depthData(from: $0.depthMap) }
        let sidecar = SampleSidecar(gravity: gravity, depthWidth: depth?.width, depthHeight: depth?.height,
                                    heading: heading, tilt: tilt, segment: segment)
        let context = ciContext

        writeGroup.enter()
        writeQueue.async { [weak self] in
            defer {
                DispatchQueue.main.async {
                    self?.pendingWrites -= 1
                    self?.writeGroup.leave()
                }
            }
            guard let cgImage = context.createCGImage(image, from: image.extent),
                  let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { return }
            var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
            if let focal35 {
                properties[kCGImagePropertyExifDictionary] = [
                    kCGImagePropertyExifFocalLenIn35mmFilm: Int(focal35.rounded())
                ] as [CFString: Any]
            }
            CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return }
            try? sidecar.save(forImage: url)
            if let depth {
                try? depth.data.write(to: SampleSidecar.depthURL(forImage: url))
            }
        }
    }

    var hint: String {
        switch state {
        case .preparing: return "正在启动 AR…"
        case .aiming: return "把十字对准物体中心，点「开始」。"
        case .capturing:
            if !trackingNormal { return "跟踪不稳定：慢一点移动，让画面里有更多纹理。" }
            if let distance, distance > 1.2 { return "离物体有点远，靠近一些，让物体占满画面。" }
            if let distance, distance < 0.15 { return "离物体太近了，退后一点。" }
            if coverage.overall.isMovingTooFast { return "转得太快了，放慢一点。" }
            guard coverage.overall.isLapComplete else { return "绕着物体慢慢走，已存 \(keyframeCount) 张。" }
            if let next = coverage.missingBands.first { return "很好。接下来\(next.advice)。" }
            return "三个高度都拍到了，点「完成」开始建模。"
        case .saving: return "正在保存照片…"
        case .finished: return "采集完成"
        case .failed(let message): return message
        }
    }
}

extension ARCaptureModel: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // 代理默认在主线程回调。
        MainActor.assumeIsolated {
            self.process(frame)
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            self.state = .failed(message)
        }
    }
}
