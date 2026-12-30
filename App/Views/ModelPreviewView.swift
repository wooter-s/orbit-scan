import QuickLook
import SceneKit
import simd
import SwiftUI
import UIKit

/// 模型预览：可拖动旋转、缩放；AR 查看用系统 Quick Look；导出可分享 USDZ / OBJ / USDA。
struct ModelPreviewView: View {
    let record: ScanRecord
    /// 追加补拍一段（录视频或 AR 采集的扫描才有）。
    var onAppend: (() -> Void)? = nil

    @State private var scene: SCNScene?
    @State private var stats: ModelStats?
    @State private var quickLookURL: URL?
    @State private var share: ShareFiles?
    @State private var exportError: String?
    @State private var exporting: ModelExporter.Format?

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                SceneModelView(scene: scene)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.secondarySystemBackground))
                    .overlay {
                        if scene == nil { ProgressView("正在加载模型…") }
                    }
                if let stats {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sizeText(stats)).font(.footnote.monospacedDigit().bold())
                        Text("约 \(ScanFormatting.count(stats.triangles)) 个三角面").font(.caption2)
                    }
                    .padding(8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(10)
                }
            }
            if let notes = record.info.qualityNotes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("建模提示", systemImage: "exclamationmark.bubble")
                        .font(.subheadline.bold())
                    ForEach(notes, id: \.self) { note in
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color.orange.opacity(0.12))
            }
            HStack(spacing: 12) {
                if let onAppend {
                    Button {
                        onAppend()
                    } label: {
                        Label("补拍一段", systemImage: "plus.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    quickLookURL = record.folder.modelURL
                } label: {
                    Label("AR 查看", systemImage: "arkit")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Menu {
                    Button("USDZ（推荐）") { export(.usdz) }
                    Button("OBJ + 贴图（zip）") { export(.obj) }
                    Button("USDA（文本）") { export(.usda) }
                } label: {
                    if let exporting {
                        Label("正在导出 \(exporting.title)…", systemImage: "hourglass")
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("导出", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(exporting != nil)
            }
            .padding()
        }
        .navigationTitle(record.info.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: record.folder.modelURL) {
            // 大模型加载要一两秒，放到后台，界面先出来。
            let url = record.folder.modelURL
            let loaded = await Task.detached(priority: .userInitiated) { () -> (SCNScene, ModelStats)? in
                guard let scene = try? SCNScene(url: url, options: [.checkConsistency: true]) else { return nil }
                return (scene, ModelStats(scene: scene))
            }.value
            scene = loaded?.0
            stats = loaded?.1
        }
        .quickLookPreview($quickLookURL)
        .sheet(item: $share) { files in
            ActivityView(items: files.urls)
                .presentationDetents([.medium, .large])
        }
        .alert("导出失败", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    /// 引导拍摄的照片带 LiDAR 深度，模型是真实尺寸；视频重建没有尺度信息，只能看比例。
    private func sizeText(_ stats: ModelStats) -> String {
        let cm = stats.size * 100
        let text = String(format: "%.1f × %.1f × %.1f cm", cm.x, cm.y, cm.z)
        return record.info.hasRealScale ? "尺寸约 \(text)" : "比例 \(text)（没有深度数据，无真实尺寸）"
    }

    /// 导出放到后台执行，大模型转换和打包不会卡住界面。
    private func export(_ format: ModelExporter.Format) {
        exporting = format
        let model = record.folder.modelURL
        let name = record.info.name
        let directory = record.folder.exportURL
        Task {
            defer { exporting = nil }
            do {
                let urls = try await Task.detached(priority: .userInitiated) {
                    try ModelExporter.export(model: model, format: format, name: name, into: directory)
                }.value
                share = ShareFiles(urls: urls)
            } catch {
                exportError = error.localizedDescription
            }
        }
    }
}

struct ShareFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// SceneKit 视图，显示加载好的 USDZ 场景。
struct SceneModelView: UIViewRepresentable {
    let scene: SCNScene?

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .clear
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.scene = scene
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        if view.scene !== scene { view.scene = scene }
    }
}

/// 模型的外包尺寸（米）和三角面数。
struct ModelStats {
    let size: SIMD3<Float>
    let triangles: Int

    init(scene: SCNScene) {
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var triangles = 0
        scene.rootNode.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            triangles += geometry.elements
                .filter { $0.primitiveType == .triangles }
                .reduce(0) { $0 + $1.primitiveCount }
            let (minCorner, maxCorner) = node.boundingBox
            for x in [minCorner.x, maxCorner.x] {
                for y in [minCorner.y, maxCorner.y] {
                    for z in [minCorner.z, maxCorner.z] {
                        let world = node.convertPosition(SCNVector3(x, y, z), to: nil)
                        let point = SIMD3<Float>(Float(world.x), Float(world.y), Float(world.z))
                        lower = simd_min(lower, point)
                        upper = simd_max(upper, point)
                    }
                }
            }
        }
        size = upper.x >= lower.x ? upper - lower : .zero
        self.triangles = triangles
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
