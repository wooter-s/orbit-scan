// swift-tools-version: 5.9
import PackageDescription

// ScanCore 是纯 Swift 逻辑（抽帧计划、清晰度、环绕覆盖、扫描目录），
// 不依赖 UIKit / RealityKit，可以在 Mac 上用 `swift test` 直接跑。
let package = Package(
    name: "OrbitScan",
    platforms: [.iOS("17.0"), .macOS("14.0")],
    products: [.library(name: "ScanCore", targets: ["ScanCore"])],
    targets: [
        .target(name: "ScanCore", path: "Shared"),
        .testTarget(name: "ScanCoreTests", dependencies: ["ScanCore"], path: "Tests")
    ]
)
