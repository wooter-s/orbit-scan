import Foundation
import ARKit
import AVFoundation
import SwiftUI  // ObjectCaptureSession 在 RealityKit 的 SwiftUI 叠加模块里，需要同时导入
#if !targetEnvironment(simulator)
import RealityKit
#endif

/// 当前设备能做什么。Object Capture 的引导拍摄和端上重建都要求 iOS 17、LiDAR 和 A14 及以上芯片。
/// ObjectCaptureSession.isSupported 声明为 @MainActor，所以整个类型放在主线程。
@MainActor
enum Capability {
    static var guidedCapture: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return ObjectCaptureSession.isSupported
        #endif
    }

    static var onDeviceReconstruction: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return PhotogrammetrySession.isSupported
        #endif
    }

    /// 本机重建的硬件上限：超过 maximumDimension 的照片、超过 maximumImages 的张数都会被忽略。
    static var reconstructionLimits: (maximumDimension: Int, maximumImages: Int)? {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard PhotogrammetrySession.isSupported else { return nil }
        let limits = PhotogrammetrySession.limits
        return (limits.maximumInputImageDimension, limits.maximumNumberOfInputImages)
        #endif
    }

    /// AR 采集需要 ARKit 世界跟踪（A12 及以上）。带 LiDAR 的机型还会记录深度，模型有真实尺寸。
    static var arCapture: Bool { ARWorldTrackingConfiguration.isSupported }
    static var arDepth: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }

    static var camera: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
    }

    static var summary: String {
        switch (guidedCapture, onDeviceReconstruction) {
        case (true, true):
            return "这台设备支持引导拍摄和本机重建。"
        case (false, true):
            return "这台设备可以用视频在本机重建，不支持引导拍摄。"
        default:
            return "这台设备不能在本机重建。视频抽帧后可在 Mac 上生成模型。"
        }
    }
}
