//
//  v1.22.0 画中画：几何断言 + 真导出像素验证 + 体检断言
//

import Foundation
import AVFoundation
import AppKit
import CoreGraphics

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if condition {
        passed += 1
    } else {
        failed += 1
        let extra = detail()
        print("  ✗ \(name)\(extra.isEmpty ? "" : "  — \(extra)")")
    }
}

func near(_ a: Double, _ b: Double, _ tolerance: Double = 1.0) -> Bool {
    abs(a - b) <= tolerance
}

// MARK: - 素材

func makeSolidVideo(path: String,
                    size: CGSize,
                    seconds: Double,
                    rgb: (Double, Double, Double),
                    fps: Int = 30) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(size.width),
        AVVideoHeightKey: Int(size.height)
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height)
        ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<Int(seconds * Double(fps)) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let pixel = buffer else { continue }
        CVPixelBufferLockBaseAddress(pixel, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel),
                                width: Int(size.width), height: Int(size.height),
                                bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        CVPixelBufferUnlockBaseAddress(pixel, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pixel, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    sem.wait()
    return url
}

struct RGB {
    var r: Double, g: Double, b: Double
    var isBlue: Bool { b > 0.4 && r < 0.4 }
    var isYellow: Bool { r > 0.5 && b < 0.4 }
    var isBlack: Bool { r < 0.12 && g < 0.12 && b < 0.12 }
    var text: String { String(format: "(%.2f,%.2f,%.2f)", r, g, b) }
}

func sample(_ url: URL, at seconds: Double, x: Double, y: Double) async -> RGB? {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    guard let cg = try? await gen.image(at: CompositionBuilder.cmt(seconds)).image else { return nil }
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let ok: Bool = data.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    guard ok else { return nil }
    let px = min(w - 1, max(0, Int(Double(w) * x)))
    let py = min(h - 1, max(0, Int(Double(h) * y)))
    let idx = (py * w + px) * 4
    return RGB(r: Double(data[idx]) / 255,
               g: Double(data[idx + 1]) / 255,
               b: Double(data[idx + 2]) / 255)
}

func export(_ build: CompositionBuild, to path: String) async -> (Bool, String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    guard let session = AVAssetExportSession(asset: build.composition,
                                             presetName: AVAssetExportPresetHighestQuality) else {
        return (false, "建会话失败")
    }
    session.outputURL = url
    session.outputFileType = .mov
    session.videoComposition = build.videoComposition
    session.audioMix = build.audioMix
    await session.export()
    if session.status == .completed { return (true, "") }
    let error = session.error as NSError?
    return (false, "code=\(error?.code ?? 0) \(error?.localizedDescription ?? "")")
}

func item(_ name: String,
          url: URL,
          start: Double,
          duration: Double,
          lane: Int = 0,
          pip: PiPStyle = PiPStyle()) -> TimelineItem {
    var clip = TimelineItem(type: .video, name: name, startTime: start, duration: duration, assetURL: url)
    clip.trackLane = lane
    clip.properties.pip = pip
    // 默认淡入淡出 0.5s 会让像素断言变成混色，测试里关掉
    clip.properties.fadeIn = 0
    clip.properties.fadeOut = 0
    return clip
}

let dir = "/tmp/aiva-pip/relink"
let renderSize = ExportResolution.r720p.size   // 1280×720
let settings = ExportSettings(resolution: .r720p, fps: 30)

var finished = false

Task {
    defer { finished = true }

    let fm = FileManager.default
    try? fm.createDirectory(atPath: "\(dir)/media", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: "\(dir)/moved", withIntermediateDirectories: true)

    // ─────────────────────────────────────────────
    print("\n【1】扫描缺失素材")
    // ─────────────────────────────────────────────
    let found = AssetRelinker.missing(
        libraryPaths: ["/a/ok.mov", "/a/gone1.mov", "/a/gone2.mov", "/a/ok.mov"],
        timelinePaths: ["/a/gone1.mov", "/a/gone1.mov", "/a/ok.mov", "/a/gone3.mov"],
        fileExists: { $0 != "/a/gone1.mov" && $0 != "/a/gone2.mov" && $0 != "/a/gone3.mov" })

    check(found.count == 3, "3 个缺失（存在的与重复路径都不算）", "\(found.map(\.name))")
    check(found.first?.path == "/a/gone1.mov", "有片段在用的排最前", found.first?.path ?? "nil")
    check(found.first?.clipCount == 2, "gone1 被 2 个片段引用", "\(found.first?.clipCount ?? -1)")
    check(found.first?.inLibrary == true, "gone1 也在素材库里")

    let gone3 = found.first { $0.path == "/a/gone3.mov" }
    check(gone3?.inLibrary == false, "gone3 只在时间线上", "\(String(describing: gone3?.inLibrary))")
    check(gone3?.clipCount == 1, "gone3 被 1 个片段引用", "\(gone3?.clipCount ?? -1)")

    check(found.last?.path == "/a/gone2.mov", "没人用的排最后", found.last?.path ?? "nil")
    check(found.last?.clipCount == 0, "gone2 没有片段在用", "\(found.last?.clipCount ?? -1)")
    check(found.first?.directory == "/a", "旧路径的文件夹能取出来", found.first?.directory ?? "nil")

    let none = AssetRelinker.missing(libraryPaths: ["/a/ok.mov"],
                                     timelinePaths: ["/a/ok.mov"],
                                     fileExists: { _ in true })
    check(none.isEmpty, "全都存在时返回空")

    let emptyPath = AssetRelinker.missing(libraryPaths: [""], timelinePaths: [""],
                                          fileExists: { _ in false })
    check(emptyPath.isEmpty, "空路径不算缺失素材")

    // ─────────────────────────────────────────────
    print("\n【2】按文件名匹配")
    // ─────────────────────────────────────────────
    let candidates = [
        URL(fileURLWithPath: "/new/Gone1.MOV"),   // 大小写不同
        URL(fileURLWithPath: "/new/gone2.mov"),
        URL(fileURLWithPath: "/new/other.mov")
    ]
    let map = AssetRelinker.match(missing: found, candidates: candidates,
                                  fileExists: { _ in true })
    check(map.count == 2, "匹配到 2 个", "\(map.keys.sorted())")
    check(map["/a/gone1.mov"]?.path == "/new/Gone1.MOV", "忽略大小写匹配", map["/a/gone1.mov"]?.path ?? "nil")
    check(map["/a/gone2.mov"]?.path == "/new/gone2.mov", "同名精确匹配")
    check(map["/a/gone3.mov"] == nil, "目录里没有同名就不硬凑")

    let vanished = AssetRelinker.match(missing: found,
                                       candidates: [URL(fileURLWithPath: "/new/gone1.mov")],
                                       fileExists: { _ in false })
    check(vanished.isEmpty, "候选文件不存在时不匹配")

    let same = AssetRelinker.match(missing: found,
                                   candidates: [URL(fileURLWithPath: "/a/gone1.mov")],
                                   fileExists: { _ in true })
    check(same.isEmpty, "新旧路径相同视为没丢")

    check(AssetRelinker.match(missing: found, candidates: [], fileExists: { _ in true }).isEmpty,
          "候选为空返回空")
    check(AssetRelinker.match(missing: [], candidates: candidates, fileExists: { _ in true }).isEmpty,
          "缺失为空返回空")

    let dup = AssetRelinker.match(missing: [found[0]],
                                  candidates: [URL(fileURLWithPath: "/x/gone1.mov"),
                                               URL(fileURLWithPath: "/y/gone1.mov")],
                                  fileExists: { _ in true })
    check(dup["/a/gone1.mov"]?.path == "/x/gone1.mov", "同名多个取第一个")

    // ─────────────────────────────────────────────
    print("\n【3】套用到时间线：只改路径，其余不动")
    // ─────────────────────────────────────────────
    var clip = TimelineItem(type: .video, name: "讲解", startTime: 1.5, duration: 3.25,
                            assetURL: URL(fileURLWithPath: "/a/gone1.mov"))
    clip.sourceStart = 0.75
    clip.transition = .crossDissolve
    clip.transitionDuration = 0.6
    clip.trackLane = 1
    clip.properties.scale = 1.3
    clip.properties.opacity = 0.8
    clip.properties.fadeIn = 0.4
    clip.properties.pip.widthRatio = 0.42
    clip.properties.pip.freeOrigin = NormalizedPoint(x: 0.2, y: 0.3)
    clip.properties.keyframes["scale"] = [Keyframe(time: 0, value: 1, easing: .linear)]

    let other = TimelineItem(type: .video, name: "别的", startTime: 0, duration: 1,
                             assetURL: URL(fileURLWithPath: "/a/ok.mov"))

    let (items, changed) = AssetRelinker.apply(["/a/gone1.mov": URL(fileURLWithPath: "/new/Gone1.MOV")],
                                               to: [clip, other])
    check(changed == 1, "只改 1 条", "\(changed)")
    check(items[0].assetURL?.path == "/new/Gone1.MOV", "路径换了", items[0].assetURL?.path ?? "nil")
    check(items[1].assetURL?.path == "/a/ok.mov", "不相干的片段不动")
    check(items[0].id == clip.id, "片段 id 不变（选中状态不会丢）")

    check(items[0].sourceStart == 0.75, "入点保留", "\(items[0].sourceStart)")
    check(near(items[0].duration, 3.25, 0.0001), "时长保留", "\(items[0].duration)")
    check(near(items[0].startTime, 1.5, 0.0001), "起点保留", "\(items[0].startTime)")
    check(items[0].transition == .crossDissolve, "转场保留")
    check(near(items[0].transitionDuration, 0.6, 0.0001), "转场时长保留")
    check(items[0].trackLane == 1, "轨道层保留")
    check(near(items[0].properties.scale, 1.3, 0.0001), "缩放保留")
    check(near(items[0].properties.opacity, 0.8, 0.0001), "不透明度保留")
    check(near(items[0].properties.fadeIn, 0.4, 0.0001), "淡入保留")
    check(near(items[0].properties.pip.widthRatio, 0.42, 0.0001), "画中画尺寸保留")
    check(near(items[0].properties.pip.freeOrigin?.x ?? -1, 0.2, 0.0001), "画中画位置保留")
    check(items[0].properties.keyframes["scale"]?.count == 1, "关键帧保留")

    let (sameItems, sameChanged) = AssetRelinker.apply([:], to: [clip, other])
    check(sameChanged == 0 && sameItems.count == 2, "空映射原样返回")

    // ─────────────────────────────────────────────
    print("\n【4】真实文件：搬走 → 扫描 → 重连")
    // ─────────────────────────────────────────────
    let originalURL = try! makeSolidVideo(path: "\(dir)/media/scene.mov",
                                          size: CGSize(width: 640, height: 360),
                                          seconds: 4, rgb: (0.15, 0.35, 0.85))
    let movedURL = URL(fileURLWithPath: "\(dir)/moved/scene.mov")
    try? fm.removeItem(at: movedURL)
    try? fm.copyItem(at: originalURL, to: movedURL)

    let assetID = await MainActor.run { () -> UUID in
        let state = AppState.shared

        let asset = MediaAsset(url: originalURL)
        state.mediaLibrary = [asset]

        var live = TimelineItem(type: .video, name: "场景", startTime: 0, duration: 2,
                                assetURL: originalURL)
        live.sourceStart = 0.5
        live.properties.scale = 1.2
        state.timeline = [live]
        state.selectedItemIDs = [live.id]

        check(state.scanMissingAssets().isEmpty, "文件还在时扫描为空")
        return asset.id
    }

    // 把原文件搬走（等价于用户在访达里挪了它）
    try? fm.removeItem(at: originalURL)

    let relinked = await MainActor.run { () -> (Int, Bool) in
        let state = AppState.shared

        let missingNow = state.scanMissingAssets()
        check(missingNow.count == 1, "搬走后扫出 1 个缺失", "\(missingNow.count)")
        check(missingNow.first?.clipCount == 1, "提示 1 个片段受影响",
              "\(missingNow.first?.clipCount ?? -1)")
        check(missingNow.first?.inLibrary == true, "素材库里的那条也算")

        state.presentAssetRelink()
        check(state.relinkCandidates.count == 1, "面板列出 1 条", "\(state.relinkCandidates.count)")

        let n = state.relinkAsset(oldPath: originalURL.path, to: movedURL)
        check(n == 1, "重连改了 1 条片段", "\(n)")
        check(state.timeline.first?.assetURL?.path == movedURL.path, "片段指向新路径",
              state.timeline.first?.assetURL?.path ?? "nil")
        check(state.scanMissingAssets().isEmpty, "重连后扫描为空")
        check(state.missingAssetCount == 0, "提示条计数归零", "\(state.missingAssetCount)")
        check(near(state.timeline.first?.properties.scale ?? 0, 1.2, 0.0001), "缩放没丢")
        check(near(state.timeline.first?.sourceStart ?? 0, 0.5, 0.0001), "入点没丢")
        return (n, true)
    }
    check(relinked.0 == 1, "重连返回 1")

    // 素材库那条要异步重读元数据，等它换完
    var waited = 0.0
    while waited < 4 {
        let done = await MainActor.run {
            let a = AppState.shared.mediaLibrary.first
            return a?.url.path == movedURL.path && (a?.duration ?? 0) > 3
        }
        if done { break }
        try? await Task.sleep(nanoseconds: 50_000_000)
        waited += 0.05
    }
    await MainActor.run {
        let state = AppState.shared
        check(state.mediaLibrary.first?.url.path == movedURL.path, "素材库引用也换了",
              state.mediaLibrary.first?.url.path ?? "nil")
        check(state.mediaLibrary.first?.id == assetID, "素材 id 不变（集合归属不会断）")
        check(state.mediaLibrary.first?.duration ?? 0 > 3, "重连后读到了新素材的时长",
              "\(state.mediaLibrary.first?.duration ?? -1)")
    }

    await MainActor.run {
        let state = AppState.shared
        state.undo()
        check(state.timeline.first?.assetURL?.path == originalURL.path, "撤销回到旧路径",
              state.timeline.first?.assetURL?.path ?? "nil")
        state.redo()
        check(state.timeline.first?.assetURL?.path == movedURL.path, "重做又回到新路径")
    }

    // ─────────────────────────────────────────────
    print("\n【5】整个文件夹重连")
    // ─────────────────────────────────────────────
    try? fm.createDirectory(atPath: "\(dir)/batch", withIntermediateDirectories: true)
    let b1 = try! makeSolidVideo(path: "\(dir)/batch/one.mov", size: CGSize(width: 320, height: 180),
                                 seconds: 2, rgb: (0.9, 0.75, 0.1))
    let b2 = try! makeSolidVideo(path: "\(dir)/batch/two.mov", size: CGSize(width: 320, height: 180),
                                 seconds: 2, rgb: (0.1, 0.8, 0.3))

    await MainActor.run {
        let state = AppState.shared

        state.mediaLibrary = []
        var a = TimelineItem(type: .video, name: "一", startTime: 0, duration: 1, assetURL: b1)
        var b = TimelineItem(type: .video, name: "二", startTime: 1, duration: 1, assetURL: b2)
        a.properties.scale = 1.4
        b.sourceStart = 0.3
        state.timeline = [a, b]
        state.selectedItemIDs = []
    }

    let oldDir = URL(fileURLWithPath: "\(dir)/batch")
    let newDir = URL(fileURLWithPath: "\(dir)/batch-moved")
    try? fm.removeItem(at: newDir)
    try? fm.moveItem(at: oldDir, to: newDir)

    await MainActor.run {
        let state = AppState.shared
        state.refreshMissingAssetCount()
        check(state.missingAssetCount == 2, "两个都缺了", "\(state.missingAssetCount)")

        state.presentAssetRelink()
        check(state.relinkCandidates.count == 2, "面板列出 2 条", "\(state.relinkCandidates.count)")

        let fixed = state.relinkAssets(inDirectory: newDir)
        check(fixed == 2, "一次修好 2 条", "\(fixed)")
        check(state.scanMissingAssets().isEmpty, "修完不再缺失")
        // /tmp 是 /private/tmp 的符号链接，FileManager 列目录会返回解析后的路径
        let resolvedOne = URL(fileURLWithPath: "\(dir)/batch-moved/one.mov").resolvingSymlinksInPath()
        let resolvedTwo = URL(fileURLWithPath: "\(dir)/batch-moved/two.mov").resolvingSymlinksInPath()
        check(state.timeline[0].assetURL?.resolvingSymlinksInPath().path == resolvedOne.path,
              "one 指向新目录", state.timeline[0].assetURL?.path ?? "nil")
        check(state.timeline[1].assetURL?.resolvingSymlinksInPath().path == resolvedTwo.path,
              "two 指向新目录", state.timeline[1].assetURL?.path ?? "nil")
        check(near(state.timeline[0].properties.scale, 1.4, 0.0001), "属性没丢")
        check(near(state.timeline[1].sourceStart, 0.3, 0.0001), "入点没丢")

        let wrong = state.relinkAssets(inDirectory: URL(fileURLWithPath: "\(dir)/media"))
        check(wrong == 0, "目录里没同名文件就不动", "\(wrong)")
    }

    // ─────────────────────────────────────────────
    print("\n【6】重连后能真导出")
    // ─────────────────────────────────────────────
    do {
        let missingPath = "\(dir)/nowhere/relink-me.mov"
        let realURL = try! makeSolidVideo(path: "\(dir)/media/relink-me.mov",
                                          size: CGSize(width: 640, height: 360),
                                          seconds: 4, rgb: (0.15, 0.35, 0.85))

        var broken = TimelineItem(type: .video, name: "丢失的镜头", startTime: 0, duration: 3,
                                  assetURL: URL(fileURLWithPath: missingPath))
        broken.properties.fadeIn = 0
        broken.properties.fadeOut = 0

        // 重连前：素材不存在，进不了合成
        let before = try? await CompositionBuilder.build(items: [broken],
                                                         renderSize: renderSize,
                                                         fps: 30)
        check(before == nil || CMTimeGetSeconds(before!.composition.duration) < 0.05,
              "重连前这条素材进不了合成",
              "duration=\(before.map { CMTimeGetSeconds($0.composition.duration) } ?? -1)")

        let (fixedItems, count) = AssetRelinker.apply([missingPath: realURL], to: [broken])
        check(count == 1, "重连映射生效", "\(count)")

        let build = try await CompositionBuilder.build(items: fixedItems,
                                                       renderSize: renderSize,
                                                       fps: 30)
        let (ok, message) = await export(build, to: "\(dir)/out-relinked.mov")
        check(ok, "重连后能导出", message)

        if ok {
            let out = URL(fileURLWithPath: "\(dir)/out-relinked.mov")
            let px = await sample(out, at: 1.5, x: 0.5, y: 0.5)
            check(px?.isBlue == true, "画面是重连后素材的蓝底", px?.text ?? "nil")
        }
    }

    print("\n─────────────────────────────")
    print("通过 \(passed) / \(passed + failed)")
    if failed > 0 { print("失败 \(failed) 条") }
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
