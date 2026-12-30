import Foundation

/// 视频帧本身不带焦距信息。把录制时相机的视场角换算成 35mm 等效焦距写进 EXIF，
/// PhotogrammetrySession 就能用它作为相机内参的初值，对齐更快、更不容易失败。
enum CameraIntrinsics {
    /// - Parameter horizontalFieldOfViewDegrees: 传感器长边方向的视场角，对应 AVCaptureDevice.Format.videoFieldOfView。
    /// - Returns: 35mm 等效焦距（毫米）。35mm 胶片长边 36mm。
    static func focalLength35mm(horizontalFieldOfViewDegrees fov: Double) -> Double? {
        guard fov > 1, fov < 179 else { return nil }
        return 18 / tan(fov * .pi / 360)
    }
}
