//
//  画中画圆角 / 描边：几何断言 + 真导出像素验证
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

let root = "/tmp/aiva-pip/corner/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

// MARK: - 1. 几何

print("\n=== 几何 ===")

var style = PiPStyle()
check(!style.hasDecoration, "默认样式没有装饰（老项目继续走系统合成器）")

style.cornerRadius = 0.2
check(style.hasDecoration, "设了圆角就算有装饰")

var borderOnly = PiPStyle()
borderOnly.borderWidth = 0.02
borderOnly.borderOpacity = 0.9
check(borderOnly.hasDecoration, "只有描边也算有装饰")

var invisibleBorder = PiPStyle()
invisibleBorder.borderWidth = 0.02
invisibleBorder.borderOpacity = 0
check(!invisibleBorder.hasDecoration, "描边透明度为 0 不算装饰")

let box = CGRect(x: 0, y: 0, width: 400, height: 200)
var radiusStyle = PiPStyle()
radiusStyle.cornerRadius = 0.25
check(abs(radiusStyle.cornerRadiusPixels(in: box) - 50) < 0.01,
      "圆角按短边算", "\(radiusStyle.cornerRadiusPixels(in: box))")

var huge = PiPStyle()
huge.cornerRadius = 5
check(abs(huge.sanitized.cornerRadius - 0.5) < 0.0001, "圆角上限夹到 0.5")
check(abs(huge.cornerRadiusPixels(in: box) - 100) < 0.01,
      "圆角超过短边一半按一半算", "\(huge.cornerRadiusPixels(in: box))")

var tiny = PiPStyle()
tiny.borderWidth = 0.001
check(tiny.borderWidthPixels(in: box) == 0, "极细描边归零（否则编码里碎成噪点）")

var normalBorder = PiPStyle()
normalBorder.borderWidth = 0.02
check(abs(normalBorder.borderWidthPixels(in: box) - 4) < 0.01,
      "描边宽度按短边算", "\(normalBorder.borderWidthPixels(in: box))")

// 老项目文件没有这些字段
let legacy = """
{"widthRatio":0.3,"position":"bottomTrailing","margin":0.04}
""".data(using: .utf8)!
if let decoded = try? JSONDecoder().decode(PiPStyle.self, from: legacy) {
    check(decoded.cornerRadius == 0, "老项目解码出直角")
    check(decoded.borderWidth == 0, "老项目解码出无描边")
    check(!decoded.hasDecoration, "老项目不会触发自绘合成器")
} else {
    check(false, "老项目 JSON 应该能解码")
}

// 往返
var roundTrip = PiPStyle()
roundTrip.cornerRadius = 0.18
roundTrip.borderWidth = 0.012
roundTrip.borderColorHex = 0x7C6BFF
roundTrip.borderOpacity = 0.6
if let data = try? JSONEncoder().encode(roundTrip),
   let back = try? JSONDecoder().decode(PiPStyle.self, from: data) {
    check(back == roundTrip, "圆角 / 描边能往返序列化")
} else {
    check(false, "序列化往返失败")
}

check(roundTrip.summary.contains("圆角"), "摘要里带圆角", roundTrip.summary)

// MARK: - 2. 真导出

let mainURL = try makeSolidVideo(path: "\(root)/main.mov",
                                 size: CGSize(width: 1280, height: 720),
                                 seconds: 3, rgb: (0.85, 0.1, 0.1))
let pipURL = try makeSolidVideo(path: "\(root)/pip.mov",
                                size: CGSize(width: 640, height: 360),
                                seconds: 3, rgb: (0.1, 0.2, 0.9))

print("\n=== 无装饰：仍然走系统合成器 ===")
do {
    var plain = PiPStyle()
    plain.widthRatio = 0.4
    plain.position = .center
    plain.margin = 0
    let items = [item("主画面", url: mainURL, start: 0, duration: 3),
                 item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: plain)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass == nil,
          "直角画中画不挂自绘合成器")
    let (ok, err) = await export(build, to: "\(root)/plain.mov")
    check(ok, "直角画中画能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/plain.mov"), at: 1.0),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "直角：中心是画中画", pixel(bmp, 0.5, 0.5).text)
        check(pixel(bmp, 0.31, 0.31).isBlue, "直角：左上角也是画中画",
              pixel(bmp, 0.31, 0.31).text)
    }
} catch {
    check(false, "无装饰路径不该抛错", "\(error)")
}

print("\n=== 圆角 ===")
do {
    var rounded = PiPStyle()
    rounded.widthRatio = 0.4
    rounded.position = .center
    rounded.margin = 0
    rounded.cornerRadius = 0.15
    let items = [item("主画面", url: mainURL, start: 0, duration: 3),
                 item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: rounded)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil,
          "圆角画中画挂上自绘合成器")

    let (ok, err) = await export(build, to: "\(root)/round.mov")
    check(ok, "圆角画中画能导出", err)

    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/round.mov"), at: 1.0),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "圆角：中心是画中画", pixel(bmp, 0.5, 0.5).text)
        check(pixel(bmp, 0.5, 0.35).isBlue, "圆角：上边缘中间还是画中画",
              pixel(bmp, 0.5, 0.35).text)
        check(pixel(bmp, 0.305, 0.305).isRed, "圆角：左上角被裁掉（露出主画面）",
              pixel(bmp, 0.305, 0.305).text)
        check(pixel(bmp, 0.695, 0.695).isRed, "圆角：右下角被裁掉",
              pixel(bmp, 0.695, 0.695).text)
        check(pixel(bmp, 0.02, 0.02).isRed, "圆角：画中画之外还是主画面",
              pixel(bmp, 0.02, 0.02).text)
    }
} catch {
    check(false, "圆角路径不该抛错", "\(error)")
}

print("\n=== 描边 ===")
do {
    var bordered = PiPStyle()
    bordered.widthRatio = 0.4
    bordered.position = .center
    bordered.margin = 0
    bordered.cornerRadius = 0.15
    bordered.borderWidth = 0.05
    bordered.borderColorHex = 0xFFFFFF
    bordered.borderOpacity = 1.0
    let items = [item("主画面", url: mainURL, start: 0, duration: 3),
                 item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: bordered)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/border.mov")
    check(ok, "描边画中画能导出", err)

    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/border.mov"), at: 1.0),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "描边：中心仍是画中画", pixel(bmp, 0.5, 0.5).text)
        // 沿 x=0.5 竖着扫上边缘，找白色
        var foundWhite = false
        var scan: [String] = []
        var y = 0.28
        while y < 0.34 {
            let p = pixel(bmp, 0.5, y)
            if p.isWhite { foundWhite = true }
            if scan.count < 6 { scan.append(String(format: "%.3f:%@", y, p.text)) }
            y += 0.002
        }
        check(foundWhite, "描边：上边缘扫到白色环", scan.joined(separator: " "))
    }
} catch {
    check(false, "描边路径不该抛错", "\(error)")
}

print("\n=== 等价性：自绘路径不能把主画面画坏 ===")
// 同一组时间线跑两遍：一份直角（系统合成器），一份圆角（自绘合成器）。
// 比对「画中画以外」的像素——这是整轮最重要的断言：
// 如果自绘把转场、淡入淡出、变换算错，这里立刻露馅。
do {
    let greenURL = try makeSolidVideo(path: "\(root)/green.mov",
                                      size: CGSize(width: 1280, height: 720),
                                      seconds: 3, rgb: (0.1, 0.7, 0.15))

    func pair(rounded: Bool) -> [TimelineItem] {
        var a = item("A", url: mainURL, start: 0, duration: 2)
        a.properties.fadeIn = 0.4
        var b = item("B", url: greenURL, start: 2, duration: 2)
        b.transition = .crossDissolve
        b.transitionDuration = 0.6
        var pip = PiPStyle()
        pip.widthRatio = 0.22
        pip.position = .bottomTrailing
        pip.margin = 0.02
        pip.cornerRadius = rounded ? 0.16 : 0
        let overlay = item("画中画", url: pipURL, start: 0, duration: 4, lane: 1, pip: pip)
        return [a, b, overlay]
    }

    let size = CGSize(width: 1280, height: 720)
    let plainBuild = try await CompositionBuilder.build(items: pair(rounded: false),
                                                        renderSize: size, fps: 30)
    let roundBuild = try await CompositionBuilder.build(items: pair(rounded: true),
                                                        renderSize: size, fps: 30)
    check(plainBuild.videoComposition?.customVideoCompositorClass == nil,
          "对照组走系统合成器")
    check(roundBuild.videoComposition?.customVideoCompositorClass != nil,
          "实验组走自绘合成器")

    let (okA, errA) = await export(plainBuild, to: "\(root)/eq-plain.mov")
    let (okB, errB) = await export(roundBuild, to: "\(root)/eq-round.mov")
    check(okA && okB, "两组都能导出", "\(errA) \(errB)")

    if okA && okB {
        // 画中画占右下角，左侧与中部都是纯主画面
        let probes: [(Double, Double, String)] = [
            (0.10, 0.50, "左侧"),
            (0.50, 0.30, "上中"),
            (0.50, 0.50, "正中"),
            (0.85, 0.25, "右上")
        ]
        // 0.5 片头淡入之后、1.9 片尾、2.0 转场起点、2.3 转场中、3.8 第二段
        let times: [Double] = [0.5, 1.9, 2.0, 2.3, 3.8]
        for t in times {
            guard let cgA = await frame(URL(fileURLWithPath: "\(root)/eq-plain.mov"), at: t),
                  let cgB = await frame(URL(fileURLWithPath: "\(root)/eq-round.mov"), at: t),
                  let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) else {
                check(false, "t=\(t) 取帧失败")
                continue
            }
            for (x, y, name) in probes {
                let pa = pixel(bmpA, x, y)
                let pb = pixel(bmpB, x, y)
                let diff = max(abs(pa.r - pb.r), max(abs(pa.g - pb.g), abs(pa.b - pb.b)))
                check(diff < 0.04, "t=\(t) \(name) 两条路径一致",
                      "系统 \(pa.text) vs 自绘 \(pb.text)，差 \(String(format: "%.3f", diff))")
            }
        }
    }
} catch {
    check(false, "等价性比对不该抛错", "\(error)")
}

print("\n=== 只有画中画、没有主画面 ===")
do {
    var solo = PiPStyle()
    solo.widthRatio = 0.5
    solo.position = .center
    solo.margin = 0
    solo.cornerRadius = 0.2
    let items = [item("画中画", url: pipURL, start: 0, duration: 2, lane: 1, pip: solo)]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/solo.mov")
    check(ok, "只有画中画也能导出（黑底兜住，不报 -11841）", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/solo.mov"), at: 0.8),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "只有画中画：中心有画面", pixel(bmp, 0.5, 0.5).text)
        check(pixel(bmp, 0.02, 0.02).isDark, "只有画中画：边角是黑底",
              pixel(bmp, 0.02, 0.02).text)
    }
} catch {
    check(false, "只有画中画的路径不该抛错", "\(error)")
}

print("\n=== 圆角 + 缩放关键帧 ===")
do {
    var keyed = PiPStyle()
    keyed.widthRatio = 0.3
    keyed.position = .center
    keyed.margin = 0
    keyed.cornerRadius = 0.2
    var clip = item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: keyed)
    clip.properties.setKeyframes([Keyframe(time: 0, value: 0.6),
                                  Keyframe(time: 2.5, value: 1.4)], for: .scale)
    let items = [item("主画面", url: mainURL, start: 0, duration: 3), clip]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/keyed.mov")
    check(ok, "带缩放关键帧的圆角画中画能导出", err)
    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/keyed.mov"), at: 1.2),
       let bmp = bitmap(cg) {
        check(pixel(bmp, 0.5, 0.5).isBlue, "缩放关键帧中段：中心有画面",
              pixel(bmp, 0.5, 0.5).text)
    }
} catch {
    check(false, "缩放关键帧路径不该抛错", "\(error)")
}

print("\n=== 导出耗时 ===")
do {
    func timed(rounded: Bool, path: String) async throws -> (Double, Bool) {
        var pip = PiPStyle()
        pip.widthRatio = 0.32
        pip.position = .bottomTrailing
        pip.cornerRadius = rounded ? 0.16 : 0
        pip.borderWidth = rounded ? 0.02 : 0
        let items = [item("主画面", url: mainURL, start: 0, duration: 6),
                     item("画中画", url: pipURL, start: 0, duration: 6, lane: 1, pip: pip)]
        let build = try await CompositionBuilder.build(items: items,
                                                       renderSize: CGSize(width: 1280, height: 720),
                                                       fps: 30)
        let begin = Date()
        let (ok, _) = await export(build, to: path)
        return (Date().timeIntervalSince(begin), ok)
    }
    let (plainTime, okA) = try await timed(rounded: false, path: "\(root)/perf-plain.mov")
    let (roundTime, okB) = try await timed(rounded: true, path: "\(root)/perf-round.mov")
    print(String(format: "  系统合成 %.2fs / 自绘合成 %.2fs", plainTime, roundTime))
    check(okA && okB, "两组都能导出")
    check(roundTime < plainTime * 6, "自绘路径没有慢到不可用",
          String(format: "%.2fs vs %.2fs", roundTime, plainTime))
} catch {
    check(false, "耗时测试不该抛错", "\(error)")
}

print("\n=== 预览：AVPlayerItem 能吃带自绘合成器的合成 ===")
do {
    var pip = PiPStyle()
    pip.widthRatio = 0.32
    pip.position = .bottomTrailing
    pip.cornerRadius = 0.16
    let items = [item("主画面", url: mainURL, start: 0, duration: 3),
                 item("画中画", url: pipURL, start: 0, duration: 3, lane: 1, pip: pip)]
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
            let w = CVPixelBufferGetWidth(buffer)
            let h = CVPixelBufferGetHeight(buffer)
            got = w > 100 && h > 100
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    player.pause()
    check(got, "预览真的出帧了（不是黑屏卡住）")
} catch {
    check(false, "预览路径不该抛错", "\(error)")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed > 0 ? 1 : 0)
