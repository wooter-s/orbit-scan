import AVFoundation
import CoreMotion
import Observation
import SwiftUI
import UIKit

/// 录制环绕视频：后置广角相机，尽量用 4K，关闭防抖（防抖会裁切画面，让相机内参不稳定，影响重建）。
/// 同时用陀螺仪统计手机转过的角度，驱动"绕一圈"进度环。
@MainActor
@Observable
final class VideoRecorder: NSObject {
    enum State: Equatable {
        case idle, preparing, ready, recording, saving, finished
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var coverage = LayeredCoverage()
    /// 当前转速（度/秒），驱动速度条。
    var speed: Double { coverage.overall.currentSpeed }
    private(set) var elapsed: TimeInterval = 0
    /// 当前相机格式的 35mm 等效焦距，抽帧时写入 EXIF 帮助重建。
    private(set) var focalLength35mm: Double?

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let output = AVCaptureMovieFileOutput()
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private let sessionQueue = DispatchQueue(label: "orbitscan.capture")
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var destination: URL?
    @ObservationIgnored private var completion: ((URL) -> Void)?
    @ObservationIgnored private var heading = HeadingIntegrator()
    @ObservationIgnored private var camera: AVCaptureDevice?
    /// 录制期间的转角轨迹，保存成 motion.json 供按角度抽帧。
    @ObservationIgnored private var track = MotionTrack()
    @ObservationIgnored private var recordStartUptime: Double?
    @ObservationIgnored private var motionDestination: URL?
    /// 用户取消或界面关闭后置为 true，之后的回调一律忽略，避免在后台继续抽帧、重建。
    @ObservationIgnored private var isShutDown = false

    func prepare() async {
        guard state == .idle else { return }
        state = .preparing
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            state = .failed("没有相机权限，请在「设置」里允许访问相机。")
            return
        }
        guard !isShutDown else { return }
        do {
            try configureSession()
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        let session = self.session
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async {
                session.startRunning()
                continuation.resume()
            }
        }
        // 等相机启动期间界面可能已经关了，这时不要再开陀螺仪。
        guard !isShutDown else {
            sessionQueue.async { session.stopRunning() }
            return
        }
        startMotion()
        state = .ready
    }

    func startRecording(to url: URL, motionURL: URL, completion: @escaping (URL) -> Void) {
        guard state == .ready else { return }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: motionURL)
        destination = url
        motionDestination = motionURL
        track = MotionTrack()
        recordStartUptime = nil
        self.completion = completion
        coverage.reset()
        elapsed = 0
        startedAt = Date()
        lockForCapture()
        output.startRecording(to: url, recordingDelegate: self)
        state = .recording
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let startedAt = self.startedAt else { return }
                self.elapsed = Date().timeIntervalSince(startedAt)
            }
        }
    }

    func stopRecording() {
        guard state == .recording else { return }
        state = .saving
        timer?.invalidate()
        output.stopRecording()
    }

    func shutdown() {
        isShutDown = true
        completion = nil
        timer?.invalidate()
        motion.stopDeviceMotionUpdates()
        if output.isRecording { output.stopRecording() }
        let session = self.session
        sessionQueue.async { session.stopRunning() }
    }

    private func configureSession() throws {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw RecorderError.noCamera
        }
        session.beginConfiguration()
        // 先加输入再判断分辨率，canSetSessionPreset 才能按这台相机的真实能力回答。
        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw RecorderError.configuration
        }
        session.addInput(input)
        if session.canSetSessionPreset(.hd4K3840x2160) {
            session.sessionPreset = .hd4K3840x2160
        } else {
            session.sessionPreset = .hd1920x1080
        }
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw RecorderError.configuration
        }
        session.addOutput(output)

        if let connection = output.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .off
            }
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if output.availableVideoCodecTypes.contains(.hevc) {
                output.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: connection)
            }
        }
        session.commitConfiguration()

        // preset 生效后 activeFormat 才是 4K 格式，这时再读视场角、设曝光上限。
        try camera.lockForConfiguration()
        if camera.isFocusPointOfInterestSupported {
            camera.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
        }
        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
        if camera.isExposurePointOfInterestSupported {
            camera.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
        }
        if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
        // 快门最慢 1/120 秒，边走边拍也不容易糊；暗处由 ISO 补亮度。
        let format = camera.activeFormat
        let fastest = format.minExposureDuration
        let slowest = format.maxExposureDuration
        var cap = CMTime(value: 1, timescale: 120)
        if CMTimeCompare(cap, fastest) < 0 { cap = fastest }
        if CMTimeCompare(cap, slowest) > 0 { cap = slowest }
        camera.activeMaxExposureDuration = cap
        if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            camera.whiteBalanceMode = .continuousAutoWhiteBalance
        }
        camera.unlockForConfiguration()

        self.camera = camera
        focalLength35mm = CameraIntrinsics.focalLength35mm(
            horizontalFieldOfViewDegrees: Double(camera.activeFormat.videoFieldOfView))
    }

    /// 预览上点按：在该处对焦和测光（录制前用；开始录制后对焦会锁定）。
    func focus(at devicePoint: CGPoint) {
        guard let camera, state == .ready else { return }
        do {
            try camera.lockForConfiguration()
            if camera.isFocusPointOfInterestSupported, camera.isFocusModeSupported(.continuousAutoFocus) {
                camera.focusPointOfInterest = devicePoint
                camera.focusMode = .continuousAutoFocus
            }
            if camera.isExposurePointOfInterestSupported, camera.isExposureModeSupported(.continuousAutoExposure) {
                camera.exposurePointOfInterest = devicePoint
                camera.exposureMode = .continuousAutoExposure
            }
            camera.unlockForConfiguration()
        } catch {}
    }

    /// 开拍时锁定白平衡和对焦：
    /// - 绕一圈时背景颜色变化会让自动白平衡漂移，贴图拼接处会出现色差；
    /// - 连续自动对焦会反复找焦、焦点可能跑到背景上，对焦变化还会让镜头等效焦距轻微变化，影响重建。
    /// 曝光保持自动（快门有上限），走到背光面时画面不会过暗。
    private func lockForCapture() {
        guard let camera else { return }
        do {
            try camera.lockForConfiguration()
            if camera.isWhiteBalanceModeSupported(.locked) { camera.whiteBalanceMode = .locked }
            if camera.isFocusModeSupported(.locked) { camera.focusMode = .locked }
            camera.unlockForConfiguration()
        } catch {
            // 锁不上不影响录制。
        }
    }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        heading.reset()
        motion.deviceMotionUpdateInterval = 1.0 / 60
        // 一直积分转角，开始录制时进度环从当前朝向算起。
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let data else { return }
            let rate = VerticalRotation.degreesPerSecond(
                rotationRate: (data.rotationRate.x, data.rotationRate.y, data.rotationRate.z),
                gravity: (data.gravity.x, data.gravity.y, data.gravity.z))
            self.heading.add(degreesPerSecond: rate, time: data.timestamp)
            if self.state == .recording {
                let tilt = CameraTilt.downwardDegrees(gravity: (data.gravity.x, data.gravity.y, data.gravity.z))
                self.coverage.add(yawDegrees: self.heading.heading, time: data.timestamp, downwardTilt: tilt)
                // CMDeviceMotion 的时间戳和 systemUptime 同一时基，减去开录时刻就是视频内的时间。
                if let start = self.recordStartUptime {
                    self.track.append(time: data.timestamp - start, heading: self.heading.heading, downwardTilt: tilt,
                                      gravity: [data.gravity.x, data.gravity.y, data.gravity.z])
                }
            }
        }
    }

    enum RecorderError: LocalizedError {
        case noCamera, configuration
        var errorDescription: String? {
            switch self {
            case .noCamera: return "找不到后置相机。"
            case .configuration: return "相机配置失败。"
            }
        }
    }
}

extension VideoRecorder: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                                from connections: [AVCaptureConnection]) {
        let now = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            self.recordStartUptime = now
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        Task { @MainActor in
            // 被中断时 error 不为空，但文件可能仍然可用。
            let saved = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
            self.timer?.invalidate()
            guard !self.isShutDown else { return }
            if error != nil && saved != true {
                self.state = .failed(error?.localizedDescription ?? "录制失败")
                return
            }
            if let motionURL = self.motionDestination, !self.track.times.isEmpty,
               let data = try? JSONEncoder().encode(self.track) {
                try? data.write(to: motionURL, options: .atomic)
            }
            self.state = .finished
            // 先断开再回调：闭包里引用了 recorder，不置空会循环引用。
            let completion = self.completion
            self.completion = nil
            completion?(outputFileURL)
        }
    }
}

/// 相机预览层。点按画面时把点换算成相机坐标交给 onTap，用来对焦测光。
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var onTap: ((CGPoint) -> Void)?

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onTap = onTap
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.onTap = onTap
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            let point = previewLayer.captureDevicePointConverted(fromLayerPoint: recognizer.location(in: self))
            onTap?(point)
        }
    }
}
