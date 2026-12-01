//
//  画中画入场 / 出场动效：曲线断言 + 真导出像素验证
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

let root = "/tmp/aiva-pip/pipmotion/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

// MARK: - 1. 默认值 / 老项目兼容

print("\n=== 默认值与老项目兼容 ===")

var motion = ItemMotion()
check(motion.enterMotion == .none, "默认没有入场动效")
check(motion.exitMotion == .none, "默认没有出场动效")
check(!motion.hasMotion, "默认 hasMotion = false")
check(near(motion.enterDuration, 0.6), "入场默认 0.6s")
check(near(motion.exitDuration, 0.6), "出场默认 0.6s")

// 画中画自己的样式里已经没有动效字段了（v1.39 提到片段级别）
var plainPip = PiPStyle()
check(near(plainPip.widthRatio, 0.32), "PiPStyle 仍然只有几何与装饰")

// v1.38 的老项目：动效存在 pip 里面，读进来要能搬到片段级别
let legacyJSON = """
{"opacity":1,"pip":{"widthRatio":0.4,"position":"bottomTrailing","margin":0.03,
 "enterMotion":"fade","enterDuration":0.9,"exitMotion":"fromLeft","exitDuration":0.4}}
""".data(using: .utf8)!
let legacy = try JSONDecoder().decode(ItemProperties.self, from: legacyJSON)
check(legacy.motion.enterMotion == .fade, "老项目：入场动效搬到了片段级",
      "\(legacy.motion.enterMotion)")
check(near(legacy.motion.enterDuration, 0.9), "老项目：入场时长搬过来了")
check(legacy.motion.exitMotion == .fromLeft, "老项目：出场动效搬过来了")
check(near(legacy.motion.exitDuration, 0.4), "老项目：出场时长搬过来了")
check(near(legacy.pip.widthRatio, 0.4), "老项目：画中画几何不受影响")

// 新字段已经存在时，老字段不该覆盖它
let bothJSON = """
{"motion":{"enterMotion":"zoom","enterDuration":0.3},
 "pip":{"enterMotion":"fade","enterDuration":0.9}}
""".data(using: .utf8)!
let bothDecoded = try JSONDecoder().decode(ItemProperties.self, from: bothJSON)
check(bothDecoded.motion.enterMotion == .zoom, "新字段优先，老字段不覆盖",
      "\(bothDecoded.motion.enterMotion)")

// 未知枚举值不该静默错位
let unknownJSON = """
{"motion":{"enterMotion":"warpDrive"}}
""".data(using: .utf8)!
check((try? JSONDecoder().decode(ItemProperties.self, from: unknownJSON)) == nil,
      "未知动效名会解码失败（走项目级兜底，不会静默错位）")

// 往返
var trip = ItemMotion()
trip.enterMotion = .zoom
trip.enterDuration = 0.9
trip.exitMotion = .fromLeft
trip.exitDuration = 0.4
let encoded = try JSONEncoder().encode(trip)
let decoded = try JSONDecoder().decode(ItemMotion.self, from: encoded)
check(decoded.enterMotion == .zoom && near(decoded.enterDuration, 0.9), "入场往返一致")
check(decoded.exitMotion == .fromLeft && near(decoded.exitDuration, 0.4), "出场往返一致")
check(decoded.hasMotion, "往返后 hasMotion 仍为 true")

// MARK: - 2. 曲线

print("\n=== 曲线 ===")

check(PiPMotion.factors(.none, progress: 0.3).isIdentity, "无动效时是恒等乘数")

let fadeStart = PiPMotion.factors(.fade, progress: 0)
let fadeMid = PiPMotion.factors(.fade, progress: 0.5)
let fadeEnd = PiPMotion.factors(.fade, progress: 1)
check(near(fadeStart.opacity, 0), "淡入起点全透明", "\(fadeStart.opacity)")
check(near(fadeEnd.opacity, 1), "淡入终点不透明")
check(fadeMid.opacity > 0.5, "缓出：中点已经过半透明（快起慢收）", "\(fadeMid.opacity)")
check(fadeStart.scale == 1 && fadeEnd.scale == 1, "淡入不改缩放")

let zoomStart = PiPMotion.factors(.zoom, progress: 0)
let zoomEnd = PiPMotion.factors(.zoom, progress: 1)
check(near(zoomStart.scale, 0.82), "放大起点 0.82 倍", "\(zoomStart.scale)")
check(near(zoomEnd.scale, 1), "放大终点 1 倍")
check(zoomStart.opacity < 0.05, "放大同时淡入")

let leftStart = PiPMotion.factors(.fromLeft, progress: 0)
let leftEnd = PiPMotion.factors(.fromLeft, progress: 1)
check(near(leftStart.dx, -1), "左侧入场起点在左一个身位", "\(leftStart.dx)")
check(near(leftEnd.dx, 0), "左侧入场终点归位")
check(leftStart.dy == 0, "左侧入场不上下动")
check(leftStart.opacity < 0.2, "滑入起点也接近全透明")

let rightStart = PiPMotion.factors(.fromRight, progress: 0)
check(near(rightStart.dx, 1), "右侧入场起点在右一个身位", "\(rightStart.dx)")

let bottomStart = PiPMotion.factors(.fromBottom, progress: 0)
check(near(bottomStart.dy, 1), "下方入场起点在下一个身位（y 向下为正）", "\(bottomStart.dy)")
check(bottomStart.dx == 0, "下方入场不左右动")

// 进度夹取
check(PiPMotion.factors(.fade, progress: -3).opacity == 0, "进度 < 0 按 0 算")
check(near(PiPMotion.factors(.fade, progress: 9).opacity, 1), "进度 > 1 按 1 算")

// MARK: - 3. 入场 + 出场合成

print("\n=== 入场 + 出场合成 ===")

let span = 4.0
// 入场 0.6s：local 0 → 全透明；local 1 → 就位
let atStart = PiPMotion.combined(enter: .fade, enterDuration: 0.6,
                                 exit: .none, exitDuration: 0.6, span: span, at: 0)
check(near(atStart.opacity, 0), "片段开头全透明", "\(atStart.opacity)")

let atMid = PiPMotion.combined(enter: .fade, enterDuration: 0.6,
                               exit: .none, exitDuration: 0.6, span: span, at: 1.5)
check(near(atMid.opacity, 1), "入场结束后完全不透明", "\(atMid.opacity)")

let atEnd = PiPMotion.combined(enter: .none, enterDuration: 0.6,
                               exit: .fade, exitDuration: 0.6, span: span, at: span)
check(near(atEnd.opacity, 0), "片段末尾全透明", "\(atEnd.opacity)")

let exitHalf = PiPMotion.combined(enter: .none, enterDuration: 0.6,
                                  exit: .fade, exitDuration: 0.6, span: span, at: span - 0.3)
check(exitHalf.opacity > 0.5, "出场中点也过半（同一曲线反向）", "\(exitHalf.opacity)")

// 两端都有：中间必须完全不透明，不能出现「一直半透明」
let both = PiPMotion.combined(enter: .fade, enterDuration: 0.6,
                              exit: .fade, exitDuration: 0.6, span: span, at: span / 2)
check(near(both.opacity, 1), "入场出场同时开，中段仍是全不透明", "\(both.opacity)")

// 时长超过半个片段：夹到半段，两个窗口不重叠
let longSpan = 1.0
let clamped = PiPMotion.combined(enter: .fade, enterDuration: 5,
                                 exit: .fade, exitDuration: 5, span: longSpan, at: 0.5)
check(clamped.opacity >= 0, "超长时长被夹住，不出现负透明度", "\(clamped.opacity)")

// 位移相加：入场从左侧 + 出场向左，两个都在同一侧也不会翻倍
let leftBoth = PiPMotion.combined(enter: .fromLeft, enterDuration: 0.5,
                                  exit: .fromLeft, exitDuration: 0.5, span: 3, at: 1.5)
check(near(leftBoth.dx, 0), "中段位移归零", "\(leftBoth.dx)")

// MARK: - 4. 采样点

print("\n=== 采样点 ===")

let offsets = PiPMotion.sampleOffsets(span: 3, enterDuration: 0.6, exitDuration: 0.6)
check(offsets.count == 16, "两个窗口各 8 个点", "\(offsets.count)")
check(offsets.allSatisfy { $0 >= 0 && $0 <= 3 }, "采样点都落在片段内")
check(offsets.contains { near($0, 0.6) }, "入场窗口末端被采到")
check(offsets.contains { near($0, 2.4) }, "出场窗口起点被采到")

let noMotionOffsets = PiPMotion.sampleOffsets(span: 3, enterDuration: 0, exitDuration: 0)
check(noMotionOffsets.isEmpty, "没有动效时不补点")

// 只有入场
let enterOnly = PiPMotion.sampleOffsets(span: 3, enterDuration: 0.5, exitDuration: 0)
check(enterOnly.count == 8, "只有入场时 8 个点")
check(enterOnly.allSatisfy { $0 <= 0.5001 }, "点都在入场窗口内")

// MARK: - 5. 变换合成

print("\n=== 变换合成 ===")

let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
let identity = PiPMotion.apply(PiPMotionFactors(), to: .identity, rect: rect)
check(identity == .identity, "恒等乘数不改变换")

// 缩放绕中心：中心点不动
let scaled = PiPMotion.apply(PiPMotionFactors(scale: 0.5), to: .identity, rect: rect)
let scaledCenter = CGPoint(x: rect.midX, y: rect.midY).applying(scaled)
check(near(Double(scaledCenter.x), 200) && near(Double(scaledCenter.y), 150),
      "缩放绕画中画中心", "\(scaledCenter)")
let scaledCorner = CGPoint(x: rect.minX, y: rect.minY).applying(scaled)
check(near(Double(scaledCorner.x), 150) && near(Double(scaledCorner.y), 125),
      "左上角向中心收一半", "\(scaledCorner)")

// 位移按矩形宽高换算
let shifted = PiPMotion.apply(PiPMotionFactors(dx: -1), to: .identity, rect: rect)
let shiftedCenter = CGPoint(x: rect.midX, y: rect.midY).applying(shifted)
check(near(Double(shiftedCenter.x), 0), "dx = -1 正好左移一个宽", "\(shiftedCenter)")

let shiftedDown = PiPMotion.apply(PiPMotionFactors(dy: 1), to: .identity, rect: rect)
let downCenter = CGPoint(x: rect.midX, y: rect.midY).applying(shiftedDown)
check(near(Double(downCenter.y), 250), "dy = +1 下移一个高", "\(downCenter)")

// 缩放 + 位移同时：先缩放再位移（中心移到 200-200=0）
let bothF = PiPMotion.apply(PiPMotionFactors(scale: 0.5, dx: -1), to: .identity, rect: rect)
let bothCenter = CGPoint(x: rect.midX, y: rect.midY).applying(bothF)
check(near(Double(bothCenter.x), 0), "缩放和位移一起用，中心按宽算", "\(bothCenter)")

// MARK: - 6. sanitize

print("\n=== 夹取 ===")

var wild = ItemMotion()
wild.enterDuration = 99
wild.exitDuration = 0.001
let clean = wild.sanitized
check(clean.enterDuration <= PiPStyle.motionDurationRange.upperBound,
      "时长上限被夹", "\(clean.enterDuration)")
check(clean.exitDuration >= PiPStyle.motionDurationRange.lowerBound,
      "时长下限被夹", "\(clean.exitDuration)")

var nanMotion = ItemMotion()
nanMotion.enterDuration = .nan
check(nanMotion.sanitized.enterDuration.isFinite, "NaN 时长回落到有限值",
      "\(nanMotion.sanitized.enterDuration)")

// MARK: - 7. 真导出

func makeSolidVideo(path: String, size: CGSize, seconds: Double,
                    rgb: (Double, Double, Double), fps: Int = 30) throws -> URL {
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
        adaptor.append(pixel, withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                          timescale: CMTimeScale(fps)))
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

let dark = try makeSolidVideo(path: "\(root)/dark.mov",
                              size: CGSize(width: 1280, height: 720),
                              seconds: 3, rgb: (0.12, 0.12, 0.12))
let blue = try makeSolidVideo(path: "\(root)/blue.mov",
                              size: CGSize(width: 1280, height: 720),
                              seconds: 3, rgb: (0.1, 0.2, 0.9))

/// 主画面（深灰）+ 画中画（蓝），画中画居中、宽 30%
func timeline(pip style: PiPStyle,
              motion: ItemMotion = ItemMotion(),
              scaleKeyframes: [Keyframe]? = nil,
              mainLane: Bool = true) -> [TimelineItem] {
    var main = TimelineItem(type: .video, name: "底", startTime: 0, duration: 3, assetURL: dark)
    main.trackLane = 0
    main.properties.fadeIn = 0
    main.properties.fadeOut = 0

    var overlay = TimelineItem(type: .video, name: "画中画", startTime: 0, duration: 3,
                               assetURL: blue)
    overlay.trackLane = 1
    overlay.properties.fadeIn = 0
    overlay.properties.fadeOut = 0
    overlay.properties.pip = style
    overlay.properties.pip.position = .center
    overlay.properties.pip.widthRatio = 0.3
    overlay.properties.motion = motion
    if let scaleKeyframes {
        overlay.properties.setKeyframes(scaleKeyframes, for: .scale)
    }
    return mainLane ? [main, overlay] : [overlay]
}

print("\n=== 真导出：淡入 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    motion.enterDuration = 0.6
    let build = try await CompositionBuilder.build(items: timeline(pip: PiPStyle(), motion: motion),
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass == nil,
          "只有动效时仍走系统合成器（不换引擎）")

    let (ok, err) = await export(build, to: "\(root)/fade.mov")
    check(ok, "淡入能导出", err)
    if ok, let cgA = await frame(URL(fileURLWithPath: "\(root)/fade.mov"), at: 0.05),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/fade.mov"), at: 1.2),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        print("  0.05s \(a.text) / 1.2s \(b.text)")
        check(a.luma < 0.25, "开头画中画还没淡进来（接近底色）", a.text)
        check(b.isBlue, "1.2s 画中画已就位", b.text)
    }
} catch {
    check(false, "淡入导出不该抛错", "\(error)")
}

print("\n=== 真导出：左侧滑入 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fromLeft
    motion.enterDuration = 0.8
    let build = try await CompositionBuilder.build(items: timeline(pip: PiPStyle(), motion: motion),
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/left.mov")
    check(ok, "左侧滑入能导出", err)
    if ok, let cgA = await frame(URL(fileURLWithPath: "\(root)/left.mov"), at: 0.05),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/left.mov"), at: 1.4),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        print("  0.05s \(a.text) / 1.4s \(b.text)")
        check(!a.isBlue, "开头中心还没有画中画（还在左边外面）", a.text)
        check(b.isBlue, "1.4s 画中画已就位", b.text)
    }
} catch {
    check(false, "左侧滑入导出不该抛错", "\(error)")
}

print("\n=== 真导出：下方滑入 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fromBottom
    motion.enterDuration = 0.8
    let build = try await CompositionBuilder.build(items: timeline(pip: PiPStyle(), motion: motion),
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/bottom.mov")
    check(ok, "下方滑入能导出", err)
    if ok, let cgA = await frame(URL(fileURLWithPath: "\(root)/bottom.mov"), at: 0.05),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/bottom.mov"), at: 1.4),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        print("  0.05s \(a.text) / 1.4s \(b.text)")
        check(!a.isBlue, "开头中心还没有画中画（还在下面）", a.text)
        check(b.isBlue, "1.4s 画中画已就位", b.text)
    }
} catch {
    check(false, "下方滑入导出不该抛错", "\(error)")
}

print("\n=== 真导出：出场淡出 ===")

do {
    var motion = ItemMotion()
    motion.exitMotion = .fade
    motion.exitDuration = 0.6
    let build = try await CompositionBuilder.build(items: timeline(pip: PiPStyle(), motion: motion),
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/exit.mov")
    check(ok, "出场淡出能导出", err)
    if ok, let cgA = await frame(URL(fileURLWithPath: "\(root)/exit.mov"), at: 1.5),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/exit.mov"), at: 2.97),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        print("  1.5s \(a.text) / 2.97s \(b.text)")
        check(a.isBlue, "中段画中画在", a.text)
        check(b.luma < 0.25, "末尾已淡出", b.text)
    }
} catch {
    check(false, "出场淡出导出不该抛错", "\(error)")
}

print("\n=== 真导出：动效 + 缩放关键帧共存 ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    motion.enterDuration = 0.6
    // 缩放关键帧：0s 1.0 → 2s 1.4（放大），动效仍要生效
    let build = try await CompositionBuilder.build(
        items: timeline(pip: PiPStyle(), motion: motion,
                        scaleKeyframes: [Keyframe(time: 0, value: 1.0),
                                         Keyframe(time: 2, value: 1.4)]),
        renderSize: CGSize(width: 1280, height: 720), fps: 30)
    let (ok, err) = await export(build, to: "\(root)/mixed.mov")
    check(ok, "动效 + 缩放关键帧能导出", err)
    if ok, let cgA = await frame(URL(fileURLWithPath: "\(root)/mixed.mov"), at: 0.05),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/mixed.mov"), at: 1.0),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        print("  0.05s \(a.text) / 1.0s \(b.text)")
        check(a.luma < 0.25, "有关键帧时淡入仍然生效", a.text)
        check(b.isBlue, "关键帧状态下画中画在", b.text)
        // 1.0s 时缩放约 1.2 倍 → 画中画左右边界外扩，取更靠外的点仍是蓝
        let outer = pixel(bmpB, 0.32, 0.5)
        check(outer.isBlue, "缩放关键帧把画中画撑宽了（0.32 处也在画中画里）", outer.text)
    }
} catch {
    check(false, "动效 + 关键帧导出不该抛错", "\(error)")
}

print("\n=== 真导出：动效 + 圆角（走自绘合成器） ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fromRight
    motion.enterDuration = 0.7
    var style = PiPStyle()
    style.cornerRadius = 0.2
    let build = try await CompositionBuilder.build(items: timeline(pip: style, motion: motion),
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil,
          "带圆角时换自绘合成器")

    let (ok, err) = await export(build, to: "\(root)/deco.mov")
    check(ok, "动效 + 圆角能导出", err)
    if ok, let cgA = await frame(URL(fileURLWithPath: "\(root)/deco.mov"), at: 0.05),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/deco.mov"), at: 1.4),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        print("  0.05s \(a.text) / 1.4s \(b.text)")
        check(!a.isBlue, "自绘路径：开头画中画还在右边外面", a.text)
        check(b.isBlue, "自绘路径：1.4s 已就位", b.text)
    }
} catch {
    check(false, "动效 + 圆角导出不该抛错", "\(error)")
}

print("\n=== 真导出：只有画中画（没有主画面） ===")

do {
    var motion = ItemMotion()
    motion.enterMotion = .fade
    let build = try await CompositionBuilder.build(items: timeline(pip: PiPStyle(), motion: motion, mainLane: false),
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/lonely.mov")
    check(ok, "只有画中画也能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/lonely.mov"), at: 1.2),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "1.2s 画中画在", pixel(bmp, 0.5, 0.5).text)
        check(pixel(bmp, 0.05, 0.05).luma < 0.1, "画外是黑底",
              pixel(bmp, 0.05, 0.05).text)
    }
} catch {
    check(false, "只有画中画的导出不该抛错", "\(error)")
}

// MARK: - 8. 耗时

print("\n=== 耗时 ===")

let t0 = Date()
for index in 0...2000 {
    _ = PiPMotion.combined(enter: .fromLeft, enterDuration: 0.6,
                           exit: .fade, exitDuration: 0.5,
                           span: 4, at: Double(index) / 500)
}
let elapsed = Date().timeIntervalSince(t0)
check(elapsed < 0.2, "2000 次采样 < 200ms", String(format: "%.4fs", elapsed))
print(String(format: "  2000 次动效采样 %.4fs", elapsed))

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
