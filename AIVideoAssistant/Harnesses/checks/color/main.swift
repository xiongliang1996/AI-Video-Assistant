//
//  调色：几何断言 + 真导出像素验证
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
    var luma: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var isGray: Bool { abs(r - g) < 0.03 && abs(g - b) < 0.03 }
    var isWhite: Bool { r > 0.7 && g > 0.7 && b > 0.7 }
    var text: String { String(format: "(%.3f,%.3f,%.3f)", r, g, b) }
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
          grade: ColorGrade = ColorGrade(),
          pip: PiPStyle = PiPStyle()) -> TimelineItem {
    var clip = TimelineItem(type: .video, name: name, startTime: start,
                            duration: duration, assetURL: url)
    clip.trackLane = lane
    clip.properties.pip = pip
    clip.properties.grade = grade
    clip.properties.fadeIn = 0
    clip.properties.fadeOut = 0
    return clip
}

/// 导一条「单片段 + 调色」的时间线，取中间帧中心像素
func gradedPixel(_ source: URL, _ grade: ColorGrade, tag: String,
                 root: String) async -> RGB? {
    let items = [item("画面", url: source, start: 0, duration: 2, grade: grade)]
    do {
        let build = try await CompositionBuilder.build(items: items,
                                                       renderSize: CGSize(width: 640, height: 360),
                                                       fps: 30)
        let path = "\(root)/\(tag).mov"
        let (ok, err) = await export(build, to: path)
        guard ok else {
            print("  导出失败 \(tag)：\(err)")
            return nil
        }
        guard let cg = await frame(URL(fileURLWithPath: path), at: 0.8),
              let bmp = bitmap(cg) else { return nil }
        return pixel(bmp, 0.5, 0.5)
    } catch {
        print("  构建失败 \(tag)：\(error)")
        return nil
    }
}

let root = "/tmp/aiva-pip/color/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

// MARK: - 1. 几何 / 编码

print("\n=== 参数 ===")

var neutral = ColorGrade()
check(neutral.isNeutral, "默认调色是中性")
check(neutral.sanitized.isNeutral, "中性值不会被夹出变化")

var clip = TimelineItem(type: .video, name: "t", startTime: 0, duration: 1)
check(!clip.properties.needsCustomCompositor, "没调色没装饰 → 不挂自绘合成器")

clip.properties.grade.exposure = 0.5
check(clip.properties.hasColorGrade, "改了曝光就算有调色")
check(clip.properties.needsCustomCompositor, "有调色 → 挂自绘合成器")

clip.properties.grade = ColorGrade()
check(!clip.properties.needsCustomCompositor, "调色改回中性 → 又不挂了")

var wild = ColorGrade()
wild.exposure = 99
wild.contrast = -5
wild.saturation = 88
wild.temperature = -42
let fixed = wild.sanitized
check(fixed.exposure == 2, "曝光夹到上限", "\(fixed.exposure)")
check(fixed.contrast == 0.5, "对比度夹到下限", "\(fixed.contrast)")
check(fixed.saturation == 2, "饱和度夹到上限", "\(fixed.saturation)")
check(fixed.temperature == -1, "色温夹到下限", "\(fixed.temperature)")

var nan = ColorGrade()
nan.exposure = Double.nan
nan.contrast = Double.infinity
check(nan.sanitized.isNeutral, "NaN / 无穷回落成中性")

check(abs(ColorGrade().kelvin - 6500) < 0.01, "0 色温对应 6500K")

// 老项目
let legacy = """
{"scale":1,"opacity":1,"volume":1,"fadeIn":0.5,"fadeOut":0.5}
""".data(using: .utf8)!
if let decoded = try? JSONDecoder().decode(ItemProperties.self, from: legacy) {
    check(decoded.grade.isNeutral, "老项目解码出中性调色")
    check(!decoded.needsCustomCompositor, "老项目不会触发自绘合成器")
} else {
    check(false, "老项目 JSON 应该能解码")
}

var roundTrip = ColorGrade()
roundTrip.exposure = -0.7
roundTrip.contrast = 1.2
roundTrip.saturation = 0.3
roundTrip.temperature = 0.4
if let data = try? JSONEncoder().encode(roundTrip),
   let back = try? JSONDecoder().decode(ColorGrade.self, from: data) {
    check(back == roundTrip, "调色能往返序列化")
} else {
    check(false, "调色序列化往返失败")
}

check(roundTrip.summary.contains("EV"), "摘要带曝光", roundTrip.summary)
check(roundTrip.summary.contains("偏暖"), "摘要带色温方向", roundTrip.summary)

// MARK: - 2. 真导出

let gray = try makeSolidVideo(path: "\(root)/gray.mov",
                              size: CGSize(width: 640, height: 360),
                              seconds: 2, rgb: (0.5, 0.5, 0.5))
let blue = try makeSolidVideo(path: "\(root)/blue.mov",
                              size: CGSize(width: 640, height: 360),
                              seconds: 2, rgb: (0.12, 0.22, 0.86))

print("\n=== 真导出 ===")

guard let base = await gradedPixel(gray, ColorGrade(), tag: "base", root: root) else {
    print("基准帧取不到，后面没法比")
    exit(1)
}
print("  基准中灰 \(base.text)")

// 曝光
var brighter = ColorGrade(); brighter.exposure = 1
var darker = ColorGrade(); darker.exposure = -1
if let up = await gradedPixel(gray, brighter, tag: "ev-up", root: root) {
    check(up.luma > base.luma + 0.10, "曝光 +1 明显变亮", "\(base.text) → \(up.text)")
}
if let down = await gradedPixel(gray, darker, tag: "ev-down", root: root) {
    check(down.luma < base.luma - 0.10, "曝光 -1 明显变暗", "\(base.text) → \(down.text)")
}

// 饱和度
var mono = ColorGrade(); mono.saturation = 0
if let grayOut = await gradedPixel(blue, mono, tag: "mono", root: root) {
    check(grayOut.isGray, "饱和度 0 变黑白", grayOut.text)
    check(grayOut.luma > 0.1 && grayOut.luma < 0.6, "黑白后亮度还在合理范围", grayOut.text)
}
if let colorOut = await gradedPixel(blue, ColorGrade(), tag: "color", root: root) {
    check(!colorOut.isGray, "不调色时是彩色的", colorOut.text)
}

// 对比度：对比度的定义是「亮暗差拉开 / 压缩」，单看中灰方向会误判
// （CIColorControls 在线性空间作用，中灰换算过去已经偏低了）。
// 所以拿暗、亮两块素材分别测：拉开时暗的更暗亮的更亮，压缩时反过来。
let darkSrc = try makeSolidVideo(path: "\(root)/dark.mov",
                                 size: CGSize(width: 640, height: 360),
                                 seconds: 2, rgb: (0.2, 0.2, 0.2))
let lightSrc = try makeSolidVideo(path: "\(root)/light.mov",
                                  size: CGSize(width: 640, height: 360),
                                  seconds: 2, rgb: (0.8, 0.8, 0.8))
var punchy = ColorGrade(); punchy.contrast = 1.5
var flat = ColorGrade(); flat.contrast = 0.5

if let darkBase = await gradedPixel(darkSrc, ColorGrade(), tag: "dark-base", root: root),
   let lightBase = await gradedPixel(lightSrc, ColorGrade(), tag: "light-base", root: root),
   let darkPunch = await gradedPixel(darkSrc, punchy, tag: "dark-punch", root: root),
   let lightPunch = await gradedPixel(lightSrc, punchy, tag: "light-punch", root: root),
   let darkFlat = await gradedPixel(darkSrc, flat, tag: "dark-flat", root: root),
   let lightFlat = await gradedPixel(lightSrc, flat, tag: "light-flat", root: root) {
    print("  暗 \(darkBase.text) / 亮 \(lightBase.text)")
    check(darkPunch.luma < darkBase.luma - 0.02, "对比度 1.5：暗的更暗",
          "\(darkBase.text) → \(darkPunch.text)")
    check(lightPunch.luma > lightBase.luma + 0.02, "对比度 1.5：亮的更亮",
          "\(lightBase.text) → \(lightPunch.text)")
    check(darkFlat.luma > darkBase.luma + 0.02, "对比度 0.5：暗的提亮",
          "\(darkBase.text) → \(darkFlat.text)")
    check(lightFlat.luma < lightBase.luma - 0.02, "对比度 0.5：亮的压暗",
          "\(lightBase.text) → \(lightFlat.text)")
    let spreadPunch = lightPunch.luma - darkPunch.luma
    let spreadFlat = lightFlat.luma - darkFlat.luma
    check(spreadPunch > spreadFlat + 0.1, "对比度确实在拉开 / 压缩亮暗差",
          String(format: "拉开 %.3f vs 压缩 %.3f", spreadPunch, spreadFlat))
}

// 色温
var warm = ColorGrade(); warm.temperature = 1
var cool = ColorGrade(); cool.temperature = -1
if let w = await gradedPixel(gray, warm, tag: "warm", root: root),
   let c = await gradedPixel(gray, cool, tag: "cool", root: root) {
    check(w.r > w.b + 0.02, "色温 +1 偏暖（红 > 蓝）", w.text)
    check(c.b > c.r + 0.02, "色温 -1 偏冷（蓝 > 红）", c.text)
}

// MARK: - 3. 调色只影响自己那层

print("\n=== 只影响自己那层 ===")
do {
    var pip = PiPStyle()
    pip.widthRatio = 0.3
    pip.position = .bottomTrailing
    pip.margin = 0.02

    var mainGrade = ColorGrade()
    mainGrade.saturation = 0   // 主画面变黑白

    let items = [item("主画面", url: blue, start: 0, duration: 2, grade: mainGrade),
                 item("画中画", url: blue, start: 0, duration: 2, lane: 1, pip: pip)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 640, height: 360),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil, "有调色 → 自绘合成器")
    let (ok, err) = await export(build, to: "\(root)/mixed.mov")
    check(ok, "主画面调色 + 画中画不调色 能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/mixed.mov"), at: 0.8),
       let bmp = bitmap(cg) {
        let left = pixel(bmp, 0.15, 0.5)
        let pipPx = pixel(bmp, 0.85, 0.85)
        check(left.isGray, "主画面被抽成黑白", left.text)
        check(!pipPx.isGray, "画中画还是彩色", pipPx.text)
    }
} catch {
    check(false, "混合调色路径不该抛错", "\(error)")
}

// MARK: - 4. 调色 + 圆角共存

print("\n=== 调色 + 圆角 ===")
do {
    var pip = PiPStyle()
    pip.widthRatio = 0.4
    pip.position = .center
    pip.margin = 0
    pip.cornerRadius = 0.15
    pip.borderWidth = 0.05
    pip.borderColorHex = 0xFFFFFF
    pip.borderOpacity = 1

    var grade = ColorGrade()
    grade.saturation = 0

    let items = [item("主画面", url: blue, start: 0, duration: 2),
                 item("画中画", url: blue, start: 0, duration: 2, lane: 1,
                      grade: grade, pip: pip)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 640, height: 360),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/both.mov")
    check(ok, "调色 + 圆角能同时导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/both.mov"), at: 0.8),
       let bmp = bitmap(cg) {
        let center = pixel(bmp, 0.5, 0.5)
        let corner = pixel(bmp, 0.31, 0.31)
        check(center.isGray, "画中画被抽成黑白", center.text)
        check(!corner.isGray, "圆角处露出的是彩色主画面", corner.text)
        // 描边不该被调色带成灰
        var foundWhite = false
        var y = 0.28
        while y < 0.34 {
            if pixel(bmp, 0.5, y).isWhite { foundWhite = true }
            y += 0.002
        }
        check(foundWhite, "白色描边没被调色影响")
    }
} catch {
    check(false, "调色 + 圆角路径不该抛错", "\(error)")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed > 0 ? 1 : 0)
