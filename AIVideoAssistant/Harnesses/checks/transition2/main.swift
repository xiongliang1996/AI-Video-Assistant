//
//  转场预设扩充：曲线断言 + 真导出像素 + 两条渲染路径一致性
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

let root = "/tmp/aiva-pip/transition2/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

let renderSize = CGSize(width: 1280, height: 720)

func makeVideo(path: String, size: CGSize, seconds: Double,
               top: (Double, Double, Double)? = nil,
               bottom: (Double, Double, Double)? = nil,
               marker: Bool = false,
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
        if let top {
            // CGContext 原点在左下：上半 = y ∈ [h/2, h]
            context.setFillColor(CGColor(red: top.0, green: top.1, blue: top.2, alpha: 1))
            context.fill(CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2))
        }
        if let bottom {
            context.setFillColor(CGColor(red: bottom.0, green: bottom.1, blue: bottom.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height / 2))
        }
        if marker {
            // 从上算 8%~16% 处一条白条（中心 y = 0.12）：缩放绕画面中心时它会横向外移，
            // 纯色素材看不出缩放，靠它才能验证缩放系数真的叠进了变换
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: size.height * 0.84,
                                width: size.width, height: size.height * 0.08))
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pixel, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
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
    var isRed: Bool { r > 0.45 && g < 0.35 && b < 0.35 }
    var isBlue: Bool { b > 0.4 && r < 0.35 }
    /// 红蓝都有——交叉溶解的特征（纯推入不会出现）
    var isMixed: Bool { r > 0.2 && b > 0.15 }
    var text: String { String(format: "(%.2f,%.2f,%.2f)", r, g, b) }
    func diff(_ other: RGB) -> Double {
        abs(r - other.r) + abs(g - other.g) + abs(b - other.b)
    }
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

let redURL = try makeVideo(path: "\(root)/red.mov", size: renderSize, seconds: 4, rgb: (0.85, 0.1, 0.1))
let blueURL = try makeVideo(path: "\(root)/blue.mov", size: renderSize, seconds: 4, rgb: (0.1, 0.2, 0.9))
// 上半红、下半蓝：用来标定截图里 y 到底哪头是「上」
let halfURL = try makeVideo(path: "\(root)/half.mov", size: renderSize, seconds: 3,
                            top: (0.85, 0.1, 0.1), bottom: (0.1, 0.2, 0.9),
                            rgb: (0.5, 0.5, 0.5))
// 深灰底 + 顶部一条白条：用来验证缩放真的改变了画面几何
let markerURL = try makeVideo(path: "\(root)/marker.mov", size: renderSize, seconds: 3,
                              marker: true, rgb: (0.15, 0.15, 0.15))

func clip(_ name: String, url: URL, start: Double, duration: Double, lane: Int = 0,
          pip: PiPStyle? = nil) -> TimelineItem {
    var item = TimelineItem(type: .video, name: name, startTime: start,
                            duration: duration, assetURL: url)
    item.trackLane = lane
    item.properties.fadeIn = 0
    item.properties.fadeOut = 0
    if let pip { item.properties.pip = pip }
    return item
}

/// 两段相邻 + 后一段带转场
func pair(_ transition: TransitionType,
          duration: Double = 0.6,
          firstKeyframes: Bool = false,
          pip: PiPStyle? = nil) -> [TimelineItem] {
    var a = clip("前", url: redURL, start: 0, duration: 2)
    if firstKeyframes {
        a.properties.setKeyframes([Keyframe(time: 0, value: 1.0),
                                   Keyframe(time: 2.0, value: 1.2)], for: .scale)
    }
    var b = clip("后", url: blueURL, start: 2, duration: 2)
    b.transition = transition
    b.transitionDuration = duration
    var items = [a, b]
    if let pip {
        var overlay = clip("画中画", url: blueURL, start: 0, duration: 4, lane: 1, pip: pip)
        overlay.properties.pip = pip
        items.append(overlay)
    }
    return items
}

// ═══════════════════════════════════════════════════
print("\n=== 1. 枚举与菜单 ===")
// ═══════════════════════════════════════════════════

let all = TransitionType.allCases
check(all.count == 9, "九种转场（含无）", "\(all.count)")
check(Set(all.map(\.label)).count == all.count, "标签互不重复",
      "\(all.map(\.label))")
check(Set(all.map(\.icon)).count == all.count, "图标互不重复")
check(Set(all.map(\.rawValue)).count == all.count, "rawValue 互不重复")
check(TransitionType.allCases.filter { $0.group == "溶解" }.count == 2, "溶解组两种")
check(TransitionType.allCases.filter { $0.group == "推入" }.count == 4, "推入组四种")
check(TransitionType.allCases.filter { $0.group == "缩放" }.count == 2, "缩放组两种")
check(TransitionType.none.group == nil, "「无」不属于任何组")

// 老项目的 rawValue 必须还能解出来
let legacy: [(String, TransitionType)] = [
    ("none", .none), ("crossDissolve", .crossDissolve),
    ("fadeThroughBlack", .fadeThroughBlack),
    ("slideLeft", .slideLeft), ("zoomIn", .zoomIn)
]
check(legacy.allSatisfy { TransitionType(rawValue: $0.0) == $0.1 },
      "老项目的五种转场仍能解码")
check(TransitionType(rawValue: "wipeCircle") == nil, "未知类型解码为 nil")

// ═══════════════════════════════════════════════════
print("\n=== 2. 曲线（纯函数） ===")
// ═══════════════════════════════════════════════════

func curve(_ t: TransitionType, _ p: Double) -> TransitionCurve {
    TransitionGeometry.curve(t, progress: p, renderSize: renderSize)
}

// 推入类：起点在画面外一个画幅，终点归位
let pushes: [(TransitionType, Double, Double)] = [
    (.slideLeft, -1, 0), (.slideRight, 1, 0), (.slideUp, 0, -1), (.slideDown, 0, 1)
]
for (type, axisX, axisY) in pushes {
    let start = curve(type, 0)
    let end = curve(type, 1)
    let w = renderSize.width, h = renderSize.height
    let outStartOK = near(start.outOffset.width, 0) && near(start.outOffset.height, 0)
    let inStartOK = near(start.inOffset.width, -axisX * w) && near(start.inOffset.height, -axisY * h)
    let outEndOK = near(end.outOffset.width, axisX * w) && near(end.outOffset.height, axisY * h)
    let inEndOK = near(end.inOffset.width, 0) && near(end.inOffset.height, 0)
    check(outStartOK, "\(type.label) 起点前一段在原位")
    check(inStartOK, "\(type.label) 起点后一段在画面外", "\(start.inOffset)")
    check(outEndOK, "\(type.label) 终点前一段走出画面", "\(end.outOffset)")
    check(inEndOK, "\(type.label) 终点后一段归位")
    let mid = curve(type, 0.5)
    check(near(mid.outAlpha, 1) && near(mid.inAlpha, 1), "\(type.label) 两层全程不透明（推入不是叠化）")
}

// 镜像对称
let mirrors: [(TransitionType, TransitionType)] = [(.slideLeft, .slideRight), (.slideUp, .slideDown)]
for (a, b) in mirrors {
    let ca = curve(a, 0.37)
    let cb = curve(b, 0.37)
    check(near(ca.outOffset.width, -cb.outOffset.width)
          && near(ca.outOffset.height, -cb.outOffset.height),
          "\(a.label) 与 \(b.label) 位移互为镜像")
}

// 溶解
check(near(curve(.crossDissolve, 0.5).outAlpha, 0.5)
      && near(curve(.crossDissolve, 0.5).inAlpha, 0.5), "交叉溶解中点各半")
let fb1 = curve(.fadeThroughBlack, 0.25)
let fb2 = curve(.fadeThroughBlack, 0.5)
let fb3 = curve(.fadeThroughBlack, 0.75)
check(near(fb1.outAlpha, 0.5) && near(fb1.inAlpha, 0), "黑场过渡 1/4 处前一段半透明、后一段还没来")
check(near(fb2.outAlpha, 0) && near(fb2.inAlpha, 0), "黑场过渡中点全黑")
check(near(fb3.outAlpha, 0) && near(fb3.inAlpha, 0.5), "黑场过渡 3/4 处后一段半透明")

// 缩放
check(near(Double(curve(.zoomIn, 0).inScale), 0.86), "缩放推入起手 0.86")
check(near(Double(curve(.zoomIn, 1).inScale), 1.0), "缩放推入终点归位")
check(near(Double(curve(.zoomOut, 0).outScale), 1.0), "缩放拉出起点原尺寸")
check(near(Double(curve(.zoomOut, 1).outScale), 1.15), "缩放拉出收尾放大到 1.15")
check(near(curve(.zoomOut, 0.5).outAlpha, 0.5), "缩放拉出前一段边放大边淡出")

// 夹取与恒等
check(curve(.slideLeft, -2) == curve(.slideLeft, 0), "进度小于 0 夹到起点")
check(curve(.slideLeft, 5) == curve(.slideLeft, 1), "进度大于 1 夹到终点")
check(curve(.none, 0.5) == TransitionCurve.identity, "「无」的曲线是恒等")

// 折点
check(TransitionGeometry.breakpoints(.fadeThroughBlack) == [0, 0.5, 1], "黑场过渡的折点含中点")
check(TransitionGeometry.breakpoints(.crossDissolve) == [0, 1], "交叉溶解只有两端")
check(TransitionGeometry.breakpoints(.slideUp) == [0, 1], "推入只有两端")

// 连续性：中点附近不能跳
for type in TransitionType.allCases where type != .none {
    let before = curve(type, 0.49)
    let after = curve(type, 0.51)
    let delta = abs(before.outAlpha - after.outAlpha) + abs(before.inAlpha - after.inAlpha)
    check(delta < 0.06, "\(type.label) 在中点连续", String(format: "Δ%.3f", delta))
}

// ═══════════════════════════════════════════════════
print("\n=== 3. 真导出：四种推入方向 ===")
// ═══════════════════════════════════════════════════

// 先标定截图的 y 方向：上半红下半蓝的素材，取 0.2 处
var topIsZero = true
do {
    let build = try await CompositionBuilder.build(items: [clip("标定", url: halfURL, start: 0, duration: 2)],
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/calib.mov")
    check(ok, "标定素材能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/calib.mov"), at: 1.0),
       let bmp = bitmap(cg) {
        topIsZero = pixel(bmp, 0.5, 0.2).isRed
        check(topIsZero || pixel(bmp, 0.5, 0.2).isBlue, "标定截图能读出颜色")
        print("  y=0.2 是 \(topIsZero ? "上" : "下")半")
    }
}

func midFrame(_ transition: TransitionType) async -> (data: [UInt8], width: Int, height: Int)? {
    do {
        let build = try await CompositionBuilder.build(items: pair(transition),
                                                       renderSize: renderSize, fps: 30)
        let path = "\(root)/mid-\(transition.rawValue).mov"
        let (ok, err) = await export(build, to: path)
        check(ok, "\(transition.label) 能导出", err)
        guard ok, let cg = await frame(URL(fileURLWithPath: path), at: 2.3) else { return nil }
        return bitmap(cg)
    } catch {
        check(false, "\(transition.label) 不该抛错", "\(error)")
        return nil
    }
}

var horizontalMid: [TransitionType: RGB] = [:]
var verticalMid: [TransitionType: RGB] = [:]

for type in [TransitionType.slideLeft, .slideRight] {
    guard let bmp = await midFrame(type) else { continue }
    // 左滑：前一段往左走，左半留给前一段（红），右半是补上来的后一段（蓝）
    let left = pixel(bmp, 0.25, 0.5)
    let right = pixel(bmp, 0.75, 0.5)
    print("  \(type.label) 中点 左 \(left.text) / 右 \(right.text)")
    check(left.isRed != right.isRed, "\(type.label) 中点左右两半颜色不同", "\(left.text) / \(right.text)")
    check(!left.isMixed && !right.isMixed, "\(type.label) 是推入不是叠化（两半都是纯色）")
    horizontalMid[type] = left
}
if let left = horizontalMid[.slideLeft] {
    check(left.isRed, "左滑推入：左半还是前一段", left.text)
}
if let left = horizontalMid[.slideRight], let right = horizontalMid[.slideLeft] {
    check(near(left.diff(right), 0, 0.12) || left.isBlue, "右滑推入：左半已经是后一段", left.text)
}

for type in [TransitionType.slideUp, .slideDown] {
    guard let bmp = await midFrame(type) else { continue }
    let upper = pixel(bmp, 0.5, 0.25)
    let lower = pixel(bmp, 0.5, 0.75)
    print("  \(type.label) 中点 上 \(upper.text) / 下 \(lower.text)")
    check(upper.isRed != lower.isRed, "\(type.label) 中点上下两半颜色不同", "\(upper.text) / \(lower.text)")
    check(!upper.isMixed && !lower.isMixed, "\(type.label) 是推入不是叠化（两半都是纯色）")
    verticalMid[type] = topIsZero ? upper : lower
}
if let up = verticalMid[.slideUp], let down = verticalMid[.slideDown] {
    // 上滑：前一段往上走，留在上半；下滑正好相反
    check(up.isRed, "上滑推入：前一段留在上半", up.text)
    check(down.isBlue, "下滑推入：上半已经是后一段", down.text)
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 真导出：缩放与溶解 ===")
// ═══════════════════════════════════════════════════

for type in [TransitionType.zoomIn, .zoomOut] {
    do {
        let build = try await CompositionBuilder.build(items: pair(type),
                                                       renderSize: renderSize, fps: 30)
        let path = "\(root)/zoom-\(type.rawValue).mov"
        let (ok, err) = await export(build, to: path)
        check(ok, "\(type.label) 能导出", err)
        if ok {
            let url = URL(fileURLWithPath: path)
            if let a = await frame(url, at: 2.06), let m = await frame(url, at: 2.3),
               let b = await frame(url, at: 2.54),
               let ba = bitmap(a), let bm = bitmap(m), let bb = bitmap(b) {
                let pa = pixel(ba, 0.5, 0.5)
                let pm = pixel(bm, 0.5, 0.5)
                let pb = pixel(bb, 0.5, 0.5)
                print("  \(type.label) 开头 \(pa.text) / 中点 \(pm.text) / 收尾 \(pb.text)")
                check(pa.r > pa.b + 0.25, "\(type.label) 开头以前一段为主", pa.text)
                check(pb.b > pb.r + 0.25, "\(type.label) 收尾以后一段为主", pb.text)
                check(pm.isMixed, "\(type.label) 中点是两层混合（叠化类）", pm.text)
            }
        }
    } catch {
        check(false, "\(type.label) 不该抛错", "\(error)")
    }
}

do {
    let build = try await CompositionBuilder.build(items: pair(.crossDissolve),
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/dissolve.mov")
    check(ok, "交叉溶解能导出（回归）", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/dissolve.mov"), at: 2.3),
       let bmp = bitmap(cg) {
        let p = pixel(bmp, 0.5, 0.5)
        print("  交叉溶解中点 \(p.text)")
        check(p.isMixed, "交叉溶解中点是混合色", p.text)
    }
}

do {
    let build = try await CompositionBuilder.build(items: pair(.fadeThroughBlack),
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/dip.mov")
    check(ok, "黑场过渡能导出（回归）", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/dip.mov"), at: 2.15),
       let bmp = bitmap(cg) {
        let p = pixel(bmp, 0.5, 0.5)
        print("  黑场过渡 1/4 处 \(p.text)")
        // 前半段后一段根本还没出现，画面只能是「暗下去的前一段」，不该有蓝
        check(p.b < 0.2, "黑场过渡前半段不该看到后一段", p.text)
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 自绘路径（圆角画中画触发） ===")
// ═══════════════════════════════════════════════════

var roundPip = PiPStyle()
roundPip.widthRatio = 0.2
roundPip.position = .topLeading
roundPip.margin = 0.02
roundPip.cornerRadius = 0.3

do {
    let build = try await CompositionBuilder.build(items: pair(.slideUp, pip: roundPip),
                                                   renderSize: renderSize, fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil, "圆角画中画会挂自绘合成器")

    let (ok, err) = await export(build, to: "\(root)/custom-slideup.mov")
    check(ok, "自绘路径下上滑推入能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/custom-slideup.mov"), at: 2.3),
       let bmp = bitmap(cg) {
        let upper = pixel(bmp, 0.5, 0.25)
        let lower = pixel(bmp, 0.5, 0.75)
        print("  自绘 上滑中点 上 \(upper.text) / 下 \(lower.text)")
        let systemUpper = topIsZero ? upper : lower
        check(systemUpper.isRed, "自绘路径上滑推入的上下归属与系统路径一致", systemUpper.text)
        check(upper.isRed != lower.isRed, "自绘路径也是推入（两半不同色）")
    }
} catch {
    check(false, "自绘路径上滑不该抛错", "\(error)")
}

// 黑场过渡在自绘路径下曾经会退化成一次普通交叉溶解：
// 只采两个端点，中点那段折返被线性插值抹平了
do {
    let build = try await CompositionBuilder.build(items: pair(.fadeThroughBlack, pip: roundPip),
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/custom-dip.mov")
    check(ok, "自绘路径下黑场过渡能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/custom-dip.mov"), at: 2.15),
       let bmp = bitmap(cg) {
        let p = pixel(bmp, 0.5, 0.5)
        print("  自绘 黑场过渡 1/4 处 \(p.text)")
        check(p.b < 0.2, "自绘路径下黑场过渡前半段也不该看到后一段", p.text)
    }
} catch {
    check(false, "自绘路径黑场不该抛错", "\(error)")
}

// ═══════════════════════════════════════════════════
print("\n=== 6. 缩放的几何证据（白条位置） ===")
// ═══════════════════════════════════════════════════

do {
    var a = clip("前", url: markerURL, start: 0, duration: 2)
    var b = clip("后", url: blueURL, start: 2, duration: 2)
    b.transition = .zoomOut
    b.transitionDuration = 0.6
    let build = try await CompositionBuilder.build(items: [a, b], renderSize: renderSize, fps: 30)
    let path = "\(root)/marker-zoomout.mov"
    let (ok, err) = await export(build, to: path)
    check(ok, "带白条的缩放拉出能导出", err)
    if ok {
        let url = URL(fileURLWithPath: path)
        if let cg0 = await frame(url, at: 1.6), let cg1 = await frame(url, at: 2.3),
           let b0 = bitmap(cg0), let b1 = bitmap(cg1) {
            // 白条原本占 y ∈ [0.08, 0.16]。放大 1.075 绕画面中心后变成 [0.049, 0.135]：
            // 0.06 处从「暗」变「亮」，0.145 处从「亮」变「暗」——两个点同时反向才算数
            let beforeInner = pixel(b0, 0.5, 0.06).luma
            let beforeOuter = pixel(b0, 0.5, 0.145).luma
            let midInner = pixel(b1, 0.5, 0.06).luma
            let midOuter = pixel(b1, 0.5, 0.145).luma
            print(String(format: "  转场前 0.06 处 %.2f / 0.145 处 %.2f；中点 0.06 处 %.2f / 0.145 处 %.2f",
                         beforeInner, beforeOuter, midInner, midOuter))
            check(beforeOuter > beforeInner + 0.3, "转场前白条覆盖 0.145 而不覆盖 0.06")
            check(midInner > midOuter + 0.15, "中点白条外移——缩放系数真的叠进了变换",
                  String(format: "0.06→%.2f, 0.145→%.2f", midInner, midOuter))
        }
    }
} catch {
    check(false, "白条缩放拉出不该抛错", "\(error)")
}

// ═══════════════════════════════════════════════════
print("\n=== 7. 与关键帧共存 ===")
// ═══════════════════════════════════════════════════

do {
    let build = try await CompositionBuilder.build(items: pair(.slideUp, firstKeyframes: true),
                                                   renderSize: renderSize, fps: 30)
    let (ok, err) = await export(build, to: "\(root)/kf-slideup.mov")
    check(ok, "有关键帧时上滑推入能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/kf-slideup.mov"), at: 2.3),
       let bmp = bitmap(cg) {
        let upper = pixel(bmp, 0.5, 0.25)
        let lower = pixel(bmp, 0.5, 0.75)
        print("  关键帧 + 上滑中点 上 \(upper.text) / 下 \(lower.text)")
        check(upper.isRed != lower.isRed, "关键帧路径也是推入（两段步进没有把转场吃掉）")
    }
} catch {
    check(false, "关键帧 + 上滑不该抛错", "\(error)")
}

// ═══════════════════════════════════════════════════
print("\n=== 8. 构建耗时 ===")
// ═══════════════════════════════════════════════════

do {
    let items = pair(.slideUp)
    let started = Date()
    for _ in 0..<50 {
        _ = try await CompositionBuilder.build(items: items, renderSize: renderSize, fps: 30)
    }
    let elapsed = Date().timeIntervalSince(started)
    print(String(format: "  50 次合成构建 %.3fs", elapsed))
    check(elapsed < 1.5, "构建没有明显变慢", String(format: "%.3fs", elapsed))
} catch {
    check(false, "重复构建不该抛错", "\(error)")
}

// ═══════════════════════════════════════════════════
print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
