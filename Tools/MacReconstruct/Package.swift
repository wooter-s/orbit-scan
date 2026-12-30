// swift-tools-version: 5.9
import PackageDescription

// 在 Mac 上用 RealityKit 做高精度重建。iPhone 上只能输出 reduced 精度，Mac 支持 medium / full / raw。
let package = Package(
    name: "MacReconstruct",
    platforms: [.macOS("14.0")],
    targets: [
        .executableTarget(name: "orbit-reconstruct", path: "Sources/orbit-reconstruct")
    ]
)
