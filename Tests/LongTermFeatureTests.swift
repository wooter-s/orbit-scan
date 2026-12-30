import XCTest
@testable import ScanCore

final class USDZArchiveTests: XCTestCase {
    /// 手工拼一个不压缩的 zip（和 USDZ 一样）。
    private func storedZip(_ files: [(String, [UInt8])]) -> Data {
        var bytes: [UInt8] = []
        func u16(_ v: Int) { bytes += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16((v >> 16) & 0xFFFF) }
        for (name, data) in files {
            let nameBytes = Array(name.utf8)
            u32(0x0403_4B50); u16(10); u16(0); u16(0); u16(0); u16(0)
            u32(0); u32(data.count); u32(data.count)
            u16(nameBytes.count); u16(0)
            bytes += nameBytes
            bytes += data
        }
        // 中央目录不需要，解析到这里就停。
        u32(0x0201_4B50)
        return Data(bytes)
    }

    func testReadsStoredEntriesAndTextures() throws {
        let zip = storedZip([("model.usdc", Array("USDC".utf8)),
                             ("0/baked_mesh_tex0.png", [0x89, 0x50, 0x4E, 0x47]),
                             ("0/baked_mesh_norm0.png", [1, 2, 3])])
        let entries = try USDZArchive.entries(in: zip)
        XCTAssertEqual(entries.map(\.name), ["model.usdc", "0/baked_mesh_tex0.png", "0/baked_mesh_norm0.png"])
        XCTAssertEqual(entries[2].data, Data([1, 2, 3]))
        XCTAssertEqual(try USDZArchive.textures(in: zip).count, 2)
    }

    func testMTLPatch() {
        let mtl = "newmtl material0\nKd 0.8 0.8 0.8\n"
        let patched = MTLPatcher.patch(mtl: mtl, textures: ["baked_mesh_tex0.png", "baked_mesh_norm0.png", "baked_mesh_ao0.png"])
        XCTAssertTrue(patched.contains("map_Kd baked_mesh_tex0.png"))
        XCTAssertTrue(patched.contains("norm baked_mesh_norm0.png"))
        XCTAssertFalse(patched.contains("ao0"))
        // 已有的贴图行不重复添加。
        XCTAssertEqual(MTLPatcher.patch(mtl: patched, textures: ["baked_mesh_tex0.png"]), patched)
    }

    func testMTLPatchCreatesMaterial() {
        let patched = MTLPatcher.patch(mtl: "", textures: ["tex.png"])
        XCTAssertTrue(patched.hasPrefix("newmtl material0"))
        XCTAssertTrue(patched.contains("map_Kd tex.png"))
    }
}

final class GapAnalysisTests: XCTestCase {
    func testGroupsUnalignedBySectorAndBand() {
        var frames: [GapAnalysis.Frame] = []
        for i in 0..<72 {
            frames.append(.init(name: "f\(i)", heading: Double(i * 5), tilt: 20, segment: 0))
        }
        // 90°～135° 之间的 9 张没对上，另有 1 张零散的。
        let unaligned = Set((18..<27).map { "f\($0)" } + ["f60"])
        let aligned = Set(frames.map(\.name)).subtracting(unaligned)
        let gaps = GapAnalysis.gaps(frames: frames, aligned: aligned)
        XCTAssertEqual(gaps.count, 1)
        XCTAssertEqual(gaps[0].fromDegrees, 90)
        XCTAssertEqual(gaps[0].toDegrees, 135)
        XCTAssertEqual(gaps[0].band, .level)
        XCTAssertEqual(gaps[0].count, 9)
        XCTAssertEqual(gaps[0].description, "从起点绕到约 90°～135° 处的平视画面有 9 张没对上")
        XCTAssertEqual(GapAnalysis.unalignedRatio(total: 72, aligned: 62), 10.0 / 72, accuracy: 1e-9)
    }

    func testSecondSegmentWording() {
        let frames = (0..<4).map { GapAnalysis.Frame(name: "g\($0)", heading: 200, tilt: 50, segment: 1) }
        let gaps = GapAnalysis.gaps(frames: frames, aligned: [])
        XCTAssertEqual(gaps.first?.description, "第 2 段拍摄中，从起点绕到约 180°～225° 处的俯拍画面有 4 张没对上")
    }
}

final class SidecarAndTrackTests: XCTestCase {
    func testTrackSampleNearest() throws {
        var track = MotionTrack()
        track.append(time: 0, heading: 0, downwardTilt: 10, gravity: [0, -1, 0])
        track.append(time: 1, heading: 30, downwardTilt: 20, gravity: [0, -0.9, -0.1])
        track.append(time: 2, heading: 60, downwardTilt: 30, gravity: [0, -0.8, -0.2])
        let sample = try XCTUnwrap(track.sample(at: 1.4))
        XCTAssertEqual(sample.heading, 30)
        XCTAssertEqual(sample.tilt, 20)
        XCTAssertEqual(sample.gravity, [0, -0.9, -0.1])
        XCTAssertEqual(track.sample(at: 5)?.heading, 60)
        XCTAssertEqual(track.sample(at: -1)?.heading, 0)
    }

    func testSidecarRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("frame_0001.jpg")
        let sidecar = SampleSidecar(gravity: [0, -1, 0], depthWidth: 256, depthHeight: 192, heading: 12, tilt: 20, segment: 0)
        try sidecar.save(forImage: image)
        XCTAssertEqual(SampleSidecar.load(forImage: image), sidecar)
        XCTAssertEqual(SampleSidecar.depthURL(forImage: image).lastPathComponent, "frame_0001.depth")
    }
}

final class DuplicateFilterTests: XCTestCase {
    func testDropsNearDuplicates() {
        var thumbs: [[UInt8]] = []
        for i in 0..<30 {
            // 第 10～14 张和第 9 张几乎一样（停顿），其余逐张变化明显。
            let value = (10...14).contains(i) ? UInt8(9 * 8) : UInt8(i * 8)
            thumbs.append([UInt8](repeating: value, count: 16))
        }
        XCTAssertEqual(DuplicateFilter.redundantIndices(thumbnails: thumbs), [10, 11, 12, 13, 14])
    }

    func testKeepsMinimum() {
        let thumbs = [[UInt8]](repeating: [UInt8](repeating: 50, count: 16), count: 25)
        XCTAssertEqual(DuplicateFilter.redundantIndices(thumbnails: thumbs, minimumKept: 20).count, 5)
    }
}

final class FolderAndImportTests: XCTestCase {
    func testSegmentsAndNextIndex() {
        let folder = ScanFolder(root: URL(fileURLWithPath: "/tmp/scan"))
        XCTAssertEqual(folder.videoURL(segment: 0).lastPathComponent, "capture.mov")
        XCTAssertEqual(folder.videoURL(segment: 1).lastPathComponent, "capture-2.mov")
        XCTAssertEqual(folder.motionURL(segment: 2).lastPathComponent, "motion-3.json")
        XCTAssertEqual(ScanFolder.nextFrameIndex(existing: ["frame_0001.jpg", "frame_0007.jpg", "frame_0007.json", "IMG_1.HEIC"]), 7)
        XCTAssertEqual(ScanFolder.nextFrameIndex(existing: []), 0)
        XCTAssertEqual(ScanFolder.frameFileName(index: ScanFolder.nextFrameIndex(existing: ["frame_0007.jpg"])), "frame_0008.jpg")
    }

    func testModeFlags() {
        XCTAssertTrue(CaptureMode.arCapture.usesVideo)
        XCTAssertTrue(CaptureMode.arCapture.supportsAppend)
        XCTAssertFalse(CaptureMode.importedVideo.supportsAppend)
        let info = ScanInfo(name: "a", createdAt: Date(), mode: .arCapture, hasDepth: true)
        XCTAssertTrue(info.hasRealScale)
        XCTAssertEqual(info.segmentCount, 1)
    }

    func testImportIssues() {
        XCTAssertEqual(ImportCheck.issues(.init(duration: 40, width: 3840, height: 2160, frameRate: 30)), [])
        let issues = ImportCheck.issues(.init(duration: 8, width: 1280, height: 720, frameRate: 15))
        XCTAssertEqual(issues.count, 3)
    }
}
