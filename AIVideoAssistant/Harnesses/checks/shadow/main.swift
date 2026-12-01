//
//  画中画投影：几何断言 + 静态渲染断言 + 真导出像素验证
//

import Foundation
import AVFoundation
import AppKit
import CoreGraphics
import CoreImage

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
        adaptor.append(pixel, withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                          timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    sem.wait()
    return url
}

// MARK: - 取像素

struct RGB {
    var r: Double, g: Double, b: Double
    var isRed: Bool { r > 0.45 && g < 0.35 && b < 0.35 }
    var isBlue: Bool { b > 0.4 && r < 0.35 && g < 0.45 }
    var isWhite: Bool { r > 0.75 && g > 0.75 && b > 0.75 }
    var isDark: Bool { r < 0.2 && g < 0.2 && b < 0.2 }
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

/// 静态阴影图上的 alpha。坐标是**位图坐标**（0 = 顶部），
/// 和 `pixel` 一致，省得每处都翻一次 CoreImage 的 y 轴
func alpha(_ bmp: (data: [UInt8], width: Int, height: Int), _ x: Double, _ y: Double) -> Double {
    let px = min(bmp.width - 1, max(0, Int(Double(bmp.width) * x)))
    let py = min(bmp.height - 1, max(0, Int(Double(bmp.height) * y)))
    return Double(bmp.data[(py * bmp.width + px) * 4 + 3]) / 255
}

// MARK: - 导出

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
    var clip = TimelineItem(type: .video, name: name, startTime: start,
                            duration: duration, assetURL: url)
    clip.trackLane = lane
    clip.properties.pip = pip
    clip.properties.fadeIn = 0
    clip.properties.fadeOut = 0
    return clip
}

let root = "/tmp/aiva-pip/shadow/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

// MARK: - 1. 几何

print("\n=== 几何 ===")

var plain = PiPStyle()
check(!plain.hasShadow, "默认没有投影")
check(!plain.hasDecoration, "默认不触发自绘合成器")

var shadowed = PiPStyle()
shadowed.shadowRadius = 0.12
check(shadowed.hasShadow, "设了半径就算有投影")
check(shadowed.hasDecoration, "投影也会让项目改走自绘合成器")

var invisible = PiPStyle()
invisible.shadowRadius = 0.12
invisible.shadowOpacity = 0
check(!invisible.hasShadow, "不透明度为 0 不算投影")
check(!invisible.hasDecoration, "看不见的投影不该拖慢导出")

var tinyShadow = PiPStyle()
tinyShadow.shadowRadius = 0.0001
check(!tinyShadow.hasShadow, "半径极小不算投影")

let box = CGRect(x: 0, y: 0, width: 400, height: 200)
var radiusStyle = PiPStyle()
radiusStyle.shadowRadius = 0.1
check(abs(radiusStyle.shadowRadiusPixels(in: box) - 20) < 0.01,
      "投影半径按短边算", "\(radiusStyle.shadowRadiusPixels(in: box))")

var offsetStyle = PiPStyle()
offsetStyle.shadowOffset = 0.05
check(offsetStyle.shadowOffsetPixels(in: box) == 0, "没开投影时偏移为 0")
offsetStyle.shadowRadius = 0.1
check(abs(offsetStyle.shadowOffsetPixels(in: box) - 10) < 0.01,
      "投影偏移按短边算", "\(offsetStyle.shadowOffsetPixels(in: box))")

var clamped = PiPStyle()
clamped.shadowRadius = 9
clamped.shadowOpacity = 5
clamped.shadowOffset = -3
let sanitized = clamped.sanitized
check(abs(sanitized.shadowRadius - 0.2) < 0.0001, "半径上限夹到 0.2",
      "\(sanitized.shadowRadius)")
check(abs(sanitized.shadowOpacity - 0.9) < 0.0001, "不透明度上限夹到 0.9",
      "\(sanitized.shadowOpacity)")
check(sanitized.shadowOffset >= 0, "负偏移夹回 0", "\(sanitized.shadowOffset)")

// 老项目文件没有这些字段
let legacy = """
{"widthRatio":0.3,"position":"bottomTrailing","margin":0.04}
""".data(using: .utf8)!
if let decoded = try? JSONDecoder().decode(PiPStyle.self, from: legacy) {
    check(decoded.shadowRadius == 0, "老项目解码出无投影")
    check(decoded.shadowOpacity > 0.4, "老项目解码出默认深浅", "\(decoded.shadowOpacity)")
    check(!decoded.hasDecoration, "老项目不会触发自绘合成器")
} else {
    check(false, "老项目 JSON 应该能解码")
}

// 往返
var roundTrip = PiPStyle()
roundTrip.cornerRadius = 0.14
roundTrip.shadowRadius = 0.13
roundTrip.shadowOpacity = 0.62
roundTrip.shadowOffset = 0.08
if let data = try? JSONEncoder().encode(roundTrip),
   let back = try? JSONDecoder().decode(PiPStyle.self, from: data) {
    check(back == roundTrip, "投影能往返序列化")
} else {
    check(false, "序列化往返失败")
}
check(roundTrip.summary.contains("投影"), "摘要里带投影", roundTrip.summary)

// MARK: - 2. 静态阴影：形状 / 方向

print("\n=== 静态阴影 ===")

let ciContext = CIContext(options: [.cacheIntermediates: false])
let shadowRect = CGRect(x: 0, y: 0, width: 200, height: 100)

func renderShadow(radius: CGFloat, blur: CGFloat, offset: CGPoint) -> (data: [UInt8], width: Int, height: Int)? {
    let image = DecorationCompositor.shadow(rect: shadowRect,
                                            radius: radius,
                                            blur: blur,
                                            offset: offset,
                                            color: CGColor(red: 0, green: 0, blue: 0, alpha: 1),
                                            opacity: 1)
    guard let cg = ciContext.createCGImage(image, from: image.extent) else { return nil }
    return bitmap(cg)
}

do {
    guard let bmp = renderShadow(radius: 30, blur: 15, offset: CGPoint(x: 0, y: -12)) else {
        check(false, "静态阴影应该能渲染出来")
        exit(1)
    }
    // 位图比 rect 大：模糊溢出边界
    check(bmp.width > 220 && bmp.height > 120, "阴影 extent 向四周扩过（模糊没被硬切）",
          "\(bmp.width)x\(bmp.height)")

    // 位图坐标：顶部 = CoreImage 的 y 大。rect 在位图里的位置要按 pad 折算
    let padX = Double(bmp.width - 200) / 2
    let padY = Double(bmp.height - 100) / 2
    func at(_ x: Double, _ y: Double) -> Double {   // 传入 rect 内坐标（CI 方向，y 向上）
        let bx = (x + padX) / Double(bmp.width)
        let by = (Double(bmp.height) - (y + padY)) / Double(bmp.height)
        return alpha(bmp, bx, by)
    }

    check(at(100, 50) > 0.9, "遮罩中心不透明", "\(at(100, 50))")
    check(at(8, 8) < at(100, 50) * 0.55, "圆角处阴影收进去了（形状跟着圆角走）",
          "角落 \(at(8, 8)) vs 中心 \(at(100, 50))")
    check(at(8, 92) < at(100, 50) * 0.55, "另一个圆角也一样", "\(at(8, 92))")

    // 偏移方向：offset 是 CI 的 (0,-12)，也就是视觉上向下
    let below = at(100, -25)      // rect 下方外侧
    let above = at(100, 125)      // rect 上方外侧
    check(below > above * 1.6, "阴影偏向下方（不是居中发光）",
          String(format: "下 %.3f / 上 %.3f", below, above))

    // 同样的偏移、去掉圆角：角落不该被收。
    // 这一组用小模糊，让「形状」本身看得清——大模糊会把圆角和直角的差别糊平
    func cornerAlpha(radius: CGFloat) -> Double {
        guard let bmp = renderShadow(radius: radius, blur: 5, offset: .zero) else { return -1 }
        let padX = Double(bmp.width - 200) / 2
        let padY = Double(bmp.height - 100) / 2
        return alpha(bmp,
                     (6 + padX) / Double(bmp.width),
                     (Double(bmp.height) - (6 + padY)) / Double(bmp.height))
    }
    let squareCorner = cornerAlpha(radius: 0)
    let roundCorner = cornerAlpha(radius: 30)
    check(squareCorner > 0.7, "直角阴影填满角落（对照）", "\(squareCorner)")
    check(roundCorner < squareCorner * 0.6, "圆角处阴影跟着收进去",
          String(format: "直角 %.3f / 圆角 %.3f", squareCorner, roundCorner))
}

// MARK: - 3. 真导出

let mainURL = try makeSolidVideo(path: "\(root)/main.mov",
                                 size: CGSize(width: 1280, height: 720),
                                 seconds: 3, rgb: (0.85, 0.1, 0.1))
let pipURL = try makeSolidVideo(path: "\(root)/pip.mov",
                                size: CGSize(width: 640, height: 360),
                                seconds: 3, rgb: (0.1, 0.2, 0.9))

print("\n=== 开投影 ===")
do {
    var style = PiPStyle()
    style.widthRatio = 0.4
    style.position = .center
    style.margin = 0
    style.shadowRadius = 0.14
    style.shadowOpacity = 0.75
    style.shadowOffset = 0.07
    let items = [item("主画面", url: mainURL, start: 0, duration: 3),
                 item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: style)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil, "投影画中画挂上自绘合成器")
    let (ok, err) = await export(build, to: "\(root)/shadow.mov")
    check(ok, "带投影能导出", err)

    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/shadow.mov"), at: 1.0),
       let bmp = bitmap(cg) {
        // 画中画居中、宽 40%，占 x 0.30…0.70、y 0.30…0.70
        let center = pixel(bmp, 0.5, 0.5)
        check(center.isBlue, "画中画本体不受投影影响", center.text)

        let below = pixel(bmp, 0.5, 0.715)   // 下边缘外侧一点
        let above = pixel(bmp, 0.5, 0.285)   // 上边缘外侧一点
        let far = pixel(bmp, 0.5, 0.95)      // 远处主画面
        check(far.isRed && far.r > 0.7, "远处主画面没被染暗", far.text)
        check(below.r < far.r - 0.12, "画中画下方被投影压暗", below.text)
        check(below.r < above.r, "下方比上方暗（偏移朝下）",
              "下 \(below.text) / 上 \(above.text)")

        let left = pixel(bmp, 0.06, 0.5)
        check(left.isRed && left.r > 0.7, "左侧远处仍是原色", left.text)
    }
} catch {
    check(false, "投影路径不该抛错", "\(error)")
}

print("\n=== 关投影：与不设投影完全等价 ===")
do {
    var withShadow = PiPStyle()
    withShadow.widthRatio = 0.4
    withShadow.position = .center
    withShadow.margin = 0
    withShadow.cornerRadius = 0.12
    withShadow.shadowRadius = 0.12

    var without = withShadow
    without.shadowRadius = 0

    let itemsA = [item("主画面", url: mainURL, start: 0, duration: 2),
                  item("画中画", url: pipURL, start: 0, duration: 2, lane: 1, pip: withShadow)]
    let itemsB = [item("主画面", url: mainURL, start: 0, duration: 2),
                  item("画中画", url: pipURL, start: 0, duration: 2, lane: 1, pip: without)]
    let buildA = try await CompositionBuilder.build(items: itemsA,
                                                    renderSize: CGSize(width: 1280, height: 720),
                                                    fps: 30)
    let buildB = try await CompositionBuilder.build(items: itemsB,
                                                    renderSize: CGSize(width: 1280, height: 720),
                                                    fps: 30)
    let (okA, errA) = await export(buildA, to: "\(root)/eq-shadow.mov")
    let (okB, errB) = await export(buildB, to: "\(root)/eq-noshadow.mov")
    check(okA && okB, "两组都能导出", "\(errA) \(errB)")

    if okA && okB,
       let cgA = await frame(URL(fileURLWithPath: "\(root)/eq-shadow.mov"), at: 0.8),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/eq-noshadow.mov"), at: 0.8),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        // 画中画本体必须一模一样：投影只是垫在下面，不许改本体像素
        for (x, y, name) in [(0.5, 0.5, "中心"), (0.5, 0.35, "上边"), (0.35, 0.5, "左边")] {
            let pa = pixel(bmpA, x, y), pb = pixel(bmpB, x, y)
            let diff = max(abs(pa.r - pb.r), max(abs(pa.g - pb.g), abs(pa.b - pb.b)))
            check(diff < 0.02, "画中画本体 \(name) 不受投影影响",
                  "\(pa.text) vs \(pb.text)")
        }
        // 远处主画面也要一致
        let fa = pixel(bmpA, 0.08, 0.08), fb = pixel(bmpB, 0.08, 0.08)
        let farDiff = max(abs(fa.r - fb.r), max(abs(fa.g - fb.g), abs(fa.b - fb.b)))
        check(farDiff < 0.02, "远处主画面一致", "\(fa.text) vs \(fb.text)")

        // 下边缘外侧必须不同（否则投影根本没画）
        let sa = pixel(bmpA, 0.5, 0.715), sb = pixel(bmpB, 0.5, 0.715)
        check(sa.r < sb.r - 0.06, "开投影后下方确实变暗", "\(sa.text) vs \(sb.text)")
    }
} catch {
    check(false, "等价性路径不该抛错", "\(error)")
}

print("\n=== 圆角 + 描边 + 投影共存 ===")
do {
    var all = PiPStyle()
    all.widthRatio = 0.4
    all.position = .center
    all.margin = 0
    all.cornerRadius = 0.18
    all.borderWidth = 0.04
    all.borderColorHex = 0xFFFFFF
    all.borderOpacity = 1
    all.shadowRadius = 0.16
    all.shadowOpacity = 0.8
    all.shadowOffset = 0.07
    let items = [item("主画面", url: mainURL, start: 0, duration: 3),
                 item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: all)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/all.mov")
    check(ok, "圆角 + 描边 + 投影能一起导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/all.mov"), at: 1.0),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "三者共存：中心是画中画", pixel(bmp, 0.5, 0.5).text)
        // 描边还在：沿上边缘竖扫找白
        var foundWhite = false
        var y = 0.29
        while y < 0.33 {
            if pixel(bmp, 0.5, y).isWhite { foundWhite = true }
            y += 0.002
        }
        check(foundWhite, "三者共存：描边没被投影盖掉")
        // 投影还在（探针贴在底边外侧，模糊会把远处抹淡）
        let below = pixel(bmp, 0.5, 0.706)
        let far = pixel(bmp, 0.5, 0.95)
        check(below.r < far.r - 0.1, "三者共存：下方仍有投影",
              "\(below.text) vs 远处 \(far.text)")
    }
} catch {
    check(false, "共存路径不该抛错", "\(error)")
}

print("\n=== 投影 + 缩放关键帧 ===")
do {
    var style = PiPStyle()
    style.widthRatio = 0.3
    style.position = .center
    style.margin = 0
    style.shadowRadius = 0.14
    var clip = item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: style)
    clip.properties.setKeyframes([Keyframe(time: 0, value: 0.6),
                                  Keyframe(time: 2.5, value: 1.4)], for: .scale)
    let items = [item("主画面", url: mainURL, start: 0, duration: 3), clip]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/keyed.mov")
    check(ok, "带缩放关键帧的投影能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/keyed.mov"), at: 1.2),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "缩放中段中心仍是画中画",
              pixel(bmp, 0.5, 0.5).text)
    }
} catch {
    check(false, "缩放关键帧路径不该抛错", "\(error)")
}

print("\n=== 只有画中画、没有主画面 ===")
do {
    var solo = PiPStyle()
    solo.widthRatio = 0.5
    solo.position = .center
    solo.margin = 0
    solo.shadowRadius = 0.14
    let items = [item("画中画", url: pipURL, start: 0, duration: 2, lane: 1, pip: solo)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/solo.mov")
    check(ok, "只有画中画也能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/solo.mov"), at: 0.8),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "只有画中画：中心有画面", pixel(bmp, 0.5, 0.5).text)
        check(pixel(bmp, 0.02, 0.02).isDark, "只有画中画：边角是黑底",
              pixel(bmp, 0.02, 0.02).text)
    }
} catch {
    check(false, "只有画中画的路径不该抛错", "\(error)")
}

print("\n=== 预览：AVPlayerItem 能吃带投影的合成 ===")
do {
    var style = PiPStyle()
    style.widthRatio = 0.32
    style.position = .bottomTrailing
    style.shadowRadius = 0.12
    let items = [item("主画面", url: mainURL, start: 0, duration: 3),
                 item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: style)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 960, height: 540),
                                                   fps: 30)
    let playerItem = AVPlayerItem(asset: build.composition)
    playerItem.videoComposition = build.videoComposition
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    playerItem.add(output)
    let player = AVPlayer(playerItem: playerItem)
    check(playerItem.videoComposition?.customVideoCompositorClass != nil,
          "预览项带着自绘合成器")

    player.play()
    var got = false
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline, !got {
        let t = player.currentTime()
        if output.hasNewPixelBuffer(forItemTime: t),
           let buffer = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
            got = CVPixelBufferGetWidth(buffer) > 100 && CVPixelBufferGetHeight(buffer) > 100
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    player.pause()
    check(got, "预览真的出帧了（不是黑屏卡住）")
} catch {
    check(false, "预览路径不该抛错", "\(error)")
}

print("\n=== 导出耗时 ===")
do {
    func timed(shadow: Bool, path: String) async throws -> (Double, Bool) {
        var pip = PiPStyle()
        pip.widthRatio = 0.32
        pip.position = .bottomTrailing
        pip.cornerRadius = 0.16
        pip.shadowRadius = shadow ? 0.12 : 0
        let items = [item("主画面", url: mainURL, start: 0, duration: 6),
                     item("画中画", url: pipURL, start: 0, duration: 6, lane: 1, pip: pip)]
        let build = try await CompositionBuilder.build(items: items,
                                                       renderSize: CGSize(width: 1280, height: 720),
                                                       fps: 30)
        let begin = Date()
        let (ok, _) = await export(build, to: path)
        return (Date().timeIntervalSince(begin), ok)
    }
    let (noShadow, okA) = try await timed(shadow: false, path: "\(root)/perf-no.mov")
    let (withShadow, okB) = try await timed(shadow: true, path: "\(root)/perf-yes.mov")
    print(String(format: "  无投影 %.2fs / 有投影 %.2fs", noShadow, withShadow))
    check(okA && okB, "两组都能导出")
    check(withShadow < noShadow * 3.5, "加投影没有慢到不可用",
          String(format: "%.2fs vs %.2fs", withShadow, noShadow))
} catch {
    check(false, "耗时测试不该抛错", "\(error)")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed > 0 ? 1 : 0)
