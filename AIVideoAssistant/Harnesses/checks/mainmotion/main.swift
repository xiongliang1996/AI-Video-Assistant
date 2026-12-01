//
//  主画面入场 / 出场动效：真导出像素验证 + 与转场/关键帧共存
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

func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.01) -> Bool {
    abs(a - b) <= tolerance
}

let root = "/tmp/aiva-pip/mainmotion/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

func makeSolidVideo(path: String, size: CGSize, seconds: Double,
                    rgb: (Double, Double, Double)) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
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
    for frame in 0..<Int(seconds * 30) {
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
        adaptor.append(pixel, withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                          timescale: 30))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    sem.wait()
    return url
}

struct RGB {
    var r: Double, g: Double, b: Double
    var luma: Double { 0.299 * r + 0.587 * g + 0.114 * b }
    var isBlue: Bool { b > 0.4 && r < 0.35 }
    var isRed: Bool { r > 0.45 && g < 0.35 && b < 0.35 }
    var text: String { String(format: "(%.2f,%.2f,%.2f)", r, g, b) }
}

func frame(_ url: URL, at seconds: Double) async -> CGImage? {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    return try? await gen.image(at: CompositionBuilder.cmt(seconds)).image
}

func bitmap(_ cg: CGImage) -> (data: [UInt8], width: Int, height: Int)? {
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let ok: Bool = data.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return false
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return ok ? (data, w, h) : nil
}

func pixel(_ bmp: (data: [UInt8], width: Int, height: Int), _ x: Double, _ y: Double) -> RGB {
    let px = min(bmp.width - 1, max(0, Int(Double(bmp.width) * x)))
    let py = min(bmp.height - 1, max(0, Int(Double(bmp.height) * y)))
    let idx = (py * bmp.width + px) * 4
    return RGB(r: Double(bmp.data[idx]) / 255,
               g: Double(bmp.data[idx + 1]) / 255,
               b: Double(bmp.data[idx + 2]) / 255)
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

let blue = try makeSolidVideo(path: "\(root)/blue.mov",
                              size: CGSize(width: 1280, height: 720),
                              seconds: 3, rgb: (0.1, 0.2, 0.9))
let red = try makeSolidVideo(path: "\(root)/red.mov",
                             size: CGSize(width: 1280, height: 720),
                             seconds: 3, rgb: (0.85, 0.1, 0.1))

func clip(_ name: String, url: URL, start: Double, duration: Double,
          motion: ItemMotion = ItemMotion()) -> TimelineItem {
    var item = TimelineItem(type: .video, name: name, startTime: start,
                            duration: duration, assetURL: url)
    item.trackLane = 0
    item.properties.fadeIn = 0
    item.properties.fadeOut = 0
    item.properties.motion = motion
    return item
}

let renderSize = CGSize(width: 1280, height: 720)

// MARK: - 1. 默认不换引擎 / 默认没有动效

print("\n=== 默认值 ===")

let plainClip = clip("plain", url: blue, start: 0, duration: 3)
check(!plainClip.properties.motion.hasMotion, "默认没有动效")
do {
    let build = try await CompositionBuilder.build(items: [plainClip],
                                                   renderSize: renderSize, fps: 30)
    check(build.videoComposition?.customVideoCompositorClass == nil,
          "没有动效时不挂自绘合成器")
} catch {
    check(false, "普通时间线不该抛错", "\(error)")
}

// MARK: - 2. 淡入

print("\n=== 真导出：主画面淡入 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    motion.enterDuration = 0.6
    let build = try await CompositionBuilder.build(
        items: [clip("淡入", url: blue, start: 0, duration: 3, motion: motion)],
        renderSize: renderSize, fps: 30)
    check(build.videoComposition?.customVideoCompositorClass == nil,
          "只有动效仍走系统合成器（不换引擎）")

    let (ok, err) = await export(build, to: "\(root)/fade.mov")
    check(ok, "主画面淡入能导出", err)
    if ok, let a = await frame(URL(fileURLWithPath: "\(root)/fade.mov"), at: 0.05),
       let b = await frame(URL(fileURLWithPath: "\(root)/fade.mov"), at: 1.2),
       let ba = bitmap(a), let bb = bitmap(b) {
        let pa = pixel(ba, 0.5, 0.5), pb = pixel(bb, 0.5, 0.5)
        print("  0.05s \(pa.text) / 1.2s \(pb.text)")
        check(pa.luma < 0.15, "开头整帧还没淡进来", pa.text)
        check(pb.isBlue, "1.2s 已是原色", pb.text)
    }
} catch {
    check(false, "主画面淡入不该抛错", "\(error)")
}

// MARK: - 3. 左侧滑入

print("\n=== 真导出：主画面左侧滑入 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fromLeft
    motion.enterDuration = 0.8
    let build = try await CompositionBuilder.build(
        items: [clip("滑入", url: blue, start: 0, duration: 3, motion: motion)],
        renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/left.mov")
    check(ok, "主画面左侧滑入能导出", err)
    if ok, let a = await frame(URL(fileURLWithPath: "\(root)/left.mov"), at: 0.05),
       let b = await frame(URL(fileURLWithPath: "\(root)/left.mov"), at: 1.4),
       let ba = bitmap(a), let bb = bitmap(b) {
        let pa = pixel(ba, 0.5, 0.5), pb = pixel(bb, 0.5, 0.5)
        let leftEdge = pixel(ba, 0.02, 0.5)
        print("  0.05s 中心 \(pa.text) / 左缘 \(leftEdge.text) / 1.4s \(pb.text)")
        check(!pa.isBlue, "开头画面中心还是黑的（整帧偏在左边外面）", pa.text)
        check(pb.isBlue, "1.4s 已就位", pb.text)
    }
} catch {
    check(false, "主画面左侧滑入不该抛错", "\(error)")
}

// MARK: - 4. 放大（缩放起点 0.82，四角露黑）

print("\n=== 真导出：主画面放大 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .zoom
    motion.enterDuration = 0.8
    let build = try await CompositionBuilder.build(
        items: [clip("放大", url: blue, start: 0, duration: 3, motion: motion)],
        renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/zoom.mov")
    check(ok, "主画面放大能导出", err)
    if ok, let a = await frame(URL(fileURLWithPath: "\(root)/zoom.mov"), at: 0.03),
       let b = await frame(URL(fileURLWithPath: "\(root)/zoom.mov"), at: 1.4),
       let ba = bitmap(a), let bb = bitmap(b) {
        let cornerA = pixel(ba, 0.01, 0.01), cornerB = pixel(bb, 0.01, 0.01)
        print("  0.03s 左上角 \(cornerA.text) / 1.4s 左上角 \(cornerB.text)")
        check(cornerA.luma < 0.1, "开头缩放不足，四角露黑", cornerA.text)
        check(cornerB.isBlue, "1.4s 铺满画幅", cornerB.text)
    }
} catch {
    check(false, "主画面放大不该抛错", "\(error)")
}

// MARK: - 5. 出场淡出

print("\n=== 真导出：主画面出场淡出 ===")

do {
    var motion = ItemMotion()
    motion.exitMotion = .fade
    motion.exitDuration = 0.6
    let build = try await CompositionBuilder.build(
        items: [clip("淡出", url: blue, start: 0, duration: 3, motion: motion)],
        renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/exit.mov")
    check(ok, "主画面淡出能导出", err)
    if ok, let a = await frame(URL(fileURLWithPath: "\(root)/exit.mov"), at: 1.5),
       let b = await frame(URL(fileURLWithPath: "\(root)/exit.mov"), at: 2.97),
       let ba = bitmap(a), let bb = bitmap(b) {
        let pa = pixel(ba, 0.5, 0.5), pb = pixel(bb, 0.5, 0.5)
        print("  1.5s \(pa.text) / 2.97s \(pb.text)")
        check(pa.isBlue, "中段在", pa.text)
        check(pb.luma < 0.15, "末尾淡出", pb.text)
    }
} catch {
    check(false, "主画面淡出不该抛错", "\(error)")
}

// MARK: - 6. 与淡入淡出叠加

print("\n=== 与 fadeIn 叠加 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    motion.enterDuration = 1.2
    var item = clip("叠加", url: blue, start: 0, duration: 3, motion: motion)
    item.properties.fadeIn = 1.2
    let build = try await CompositionBuilder.build(items: [item],
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/both.mov")
    check(ok, "动效 + 淡入能导出", err)
    if ok, let a = await frame(URL(fileURLWithPath: "\(root)/both.mov"), at: 0.3),
       let b = await frame(URL(fileURLWithPath: "\(root)/both.mov"), at: 1.5),
       let ba = bitmap(a), let bb = bitmap(b) {
        let pa = pixel(ba, 0.5, 0.5), pb = pixel(bb, 0.5, 0.5)
        // 0.3s：fadeIn 给 0.25，动效再乘 0.36 左右 → 明显比单 fadeIn 更暗
        print("  0.3s \(pa.text) / 1.5s \(pb.text)")
        check(pa.luma < 0.12, "两个淡入相乘，开头更暗", pa.text)
        check(pb.isBlue, "1.5s 恢复原色", pb.text)
    }
} catch {
    check(false, "动效 + 淡入不该抛错", "\(error)")
}

// MARK: - 7. 与缩放关键帧共存

print("\n=== 与缩放关键帧共存 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    motion.enterDuration = 0.6
    var item = clip("关键帧", url: blue, start: 0, duration: 3, motion: motion)
    item.properties.setKeyframes([Keyframe(time: 0, value: 1.0),
                                  Keyframe(time: 2.5, value: 1.3)], for: .scale)
    let build = try await CompositionBuilder.build(items: [item],
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/keyed.mov")
    check(ok, "动效 + 缩放关键帧能导出", err)
    if ok, let a = await frame(URL(fileURLWithPath: "\(root)/keyed.mov"), at: 0.05),
       let b = await frame(URL(fileURLWithPath: "\(root)/keyed.mov"), at: 2.4),
       let ba = bitmap(a), let bb = bitmap(b) {
        let pa = pixel(ba, 0.5, 0.5), pb = pixel(bb, 0.5, 0.5)
        print("  0.05s \(pa.text) / 2.4s \(pb.text)")
        check(pa.luma < 0.15, "有关键帧时入场淡入仍然生效", pa.text)
        check(pb.isBlue, "2.4s 仍在画面里", pb.text)
        // 关键帧放大到 1.3 → 边缘还是原色（铺满）
        check(pixel(bb, 0.02, 0.02).isBlue, "缩放关键帧生效（边角仍是画面）",
              pixel(bb, 0.02, 0.02).text)
    }
} catch {
    check(false, "动效 + 关键帧不该抛错", "\(error)")
}

// MARK: - 8. 转场区间里由转场接管

print("\n=== 转场里入场让位给转场 ===")

do {
    // A（红）→ B（蓝），交叉溶解 0.5s；B 带「左侧滑入」
    var motion = ItemMotion()
    motion.enterMotion = .fromLeft
    motion.enterDuration = 0.8
    var a = clip("A", url: red, start: 0, duration: 2)
    a.transition = .crossDissolve
    a.transitionDuration = 0.5
    let b = clip("B", url: blue, start: 1.5, duration: 2, motion: motion)

    // 对照组：B 不带动效
    var a2 = clip("A2", url: red, start: 0, duration: 2)
    a2.transition = .crossDissolve
    a2.transitionDuration = 0.5
    let b2 = clip("B2", url: blue, start: 1.5, duration: 2)

    let withMotion = try await CompositionBuilder.build(items: [a, b],
                                                        renderSize: renderSize, fps: 30)
    let without = try await CompositionBuilder.build(items: [a2, b2],
                                                     renderSize: renderSize, fps: 30)
    let okA = await export(withMotion, to: "\(root)/tr-motion.mov")
    let okB = await export(without, to: "\(root)/tr-plain.mov")
    check(okA.0, "带动效的转场能导出", okA.1)
    check(okB.0, "对照转场能导出", okB.1)

    if okA.0, okB.0,
       let fa = await frame(URL(fileURLWithPath: "\(root)/tr-motion.mov"), at: 1.6),
       let fb = await frame(URL(fileURLWithPath: "\(root)/tr-plain.mov"), at: 1.6),
       let ba = bitmap(fa), let bb = bitmap(fb) {
        // 转场区间里 B 的入场动效被跳过 → 两段画面应当逐点一致
        var maxDiff = 0.0
        for x in stride(from: 0.05, through: 0.95, by: 0.1) {
            let pa = pixel(ba, x, 0.5), pb = pixel(bb, x, 0.5)
            maxDiff = max(maxDiff, abs(pa.r - pb.r) + abs(pa.g - pb.g) + abs(pa.b - pb.b))
        }
        print(String(format: "  转场中段逐点最大差 %.3f", maxDiff))
        check(maxDiff < 0.06, "转场区间里入场动效被跳过（与不带动效逐点一致）",
              String(format: "%.3f", maxDiff))
    }
} catch {
    check(false, "转场对比不该抛错", "\(error)")
}

// MARK: - 9. 自绘路径（有调色）也生效

print("\n=== 自绘路径（带调色） ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    motion.enterDuration = 0.6
    var item = clip("调色", url: blue, start: 0, duration: 3, motion: motion)
    item.properties.grade = ColorGrade(exposure: 0.3, contrast: 1.1,
                                       saturation: 1.0, temperature: 0.2)
    let build = try await CompositionBuilder.build(items: [item],
                                                   renderSize: renderSize, fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil,
          "有调色时换自绘合成器")

    let (ok, err) = await export(build, to: "\(root)/custom.mov")
    check(ok, "自绘路径的动效能导出", err)
    if ok, let a = await frame(URL(fileURLWithPath: "\(root)/custom.mov"), at: 0.05),
       let b = await frame(URL(fileURLWithPath: "\(root)/custom.mov"), at: 1.4),
       let ba = bitmap(a), let bb = bitmap(b) {
        let pa = pixel(ba, 0.5, 0.5), pb = pixel(bb, 0.5, 0.5)
        print("  0.05s \(pa.text) / 1.4s \(pb.text)")
        check(pa.luma < 0.15, "自绘路径：开头还没淡进来", pa.text)
        check(pb.isBlue, "自绘路径：1.4s 已就位", pb.text)
    }
} catch {
    check(false, "自绘路径动效不该抛错", "\(error)")
}

// MARK: - 10. 相邻片段不受影响

print("\n=== 相邻片段不受影响 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    motion.enterDuration = 0.6
    let a = clip("前", url: red, start: 0, duration: 1.5)
    let b = clip("后", url: blue, start: 1.5, duration: 1.5, motion: motion)
    let build = try await CompositionBuilder.build(items: [a, b],
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/adjacent.mov")
    check(ok, "相邻片段能导出", err)
    if ok, let a1 = await frame(URL(fileURLWithPath: "\(root)/adjacent.mov"), at: 1.0),
       let a2 = await frame(URL(fileURLWithPath: "\(root)/adjacent.mov"), at: 1.55),
       let a3 = await frame(URL(fileURLWithPath: "\(root)/adjacent.mov"), at: 2.2),
       let b1 = bitmap(a1), let b2 = bitmap(a2), let b3 = bitmap(a3) {
        check(pixel(b1, 0.5, 0.5).isRed, "前一段正常", pixel(b1, 0.5, 0.5).text)
        check(pixel(b2, 0.5, 0.5).luma < 0.15, "后一段开头是淡入的黑",
              pixel(b2, 0.5, 0.5).text)
        check(pixel(b3, 0.5, 0.5).isBlue, "后一段后面正常", pixel(b3, 0.5, 0.5).text)
    }
} catch {
    check(false, "相邻片段不该抛错", "\(error)")
}

// MARK: - 11. 耗时

print("\n=== 耗时 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fromLeft
    motion.exitMotion = .fade
    let t0 = Date()
    for _ in 0..<50 {
        _ = try? await CompositionBuilder.build(
            items: [clip("t", url: blue, start: 0, duration: 3, motion: motion)],
            renderSize: renderSize, fps: 30)
    }
    let elapsed = Date().timeIntervalSince(t0)
    print(String(format: "  50 次构建 %.3fs", elapsed))
    check(elapsed < 5, "50 次构建 < 5s", String(format: "%.3fs", elapsed))
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
