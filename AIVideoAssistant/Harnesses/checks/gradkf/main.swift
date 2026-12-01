//
//  调色关键帧：插值断言 + 真导出像素验证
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
    var luma: Double { 0.299 * r + 0.587 * g + 0.114 * b }
    var isRed: Bool { r > 0.45 && g < 0.35 && b < 0.35 }
    var isBlue: Bool { b > 0.4 && r < 0.35 && g < 0.45 }
    /// 三通道接近 = 灰
    var isGray: Bool {
        let hi = max(r, max(g, b)), lo = min(r, min(g, b))
        return hi - lo < 0.12
    }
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

let root = "/tmp/aiva-pip/gradkf/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

// MARK: - 1. 属性与插值

print("\n=== 属性与插值 ===")

check(AnimatableProperty.allCases.count == 7, "可动画属性扩到 7 个",
      "\(AnimatableProperty.allCases.count)")
check(AnimatableProperty.colorGradeProperties.count == 4, "调色分量 4 个")
check(AnimatableProperty.exposure.isColorGrade, "曝光属于调色组")
check(!AnimatableProperty.scale.isColorGrade, "缩放不属于调色组")

var props = ItemProperties()
check(!props.hasColorGradeKeyframes, "默认没有调色关键帧")
check(props.resolvedGrade(at: 1.0).isNeutral, "没有关键帧时返回中性值")
check(!props.needsCustomCompositor, "没有关键帧不触发自绘合成器")

props.grade = ColorGrade(exposure: 0.5, contrast: 1.2, saturation: 0.8, temperature: 0.3)
check(abs(AnimatableProperty.exposure.staticValue(props) - 0.5) < 1e-9,
      "静态值读的是 grade.exposure")
check(abs(AnimatableProperty.saturation.staticValue(props) - 0.8) < 1e-9,
      "静态值读的是 grade.saturation")
check(abs(props.resolvedGrade(at: 0).exposure - 0.5) < 1e-9, "没关键帧时 resolved 就是静态值")

// 曝光：0s → -2，2s → +2
props.setKeyframes([Keyframe(time: 0, value: -2), Keyframe(time: 2, value: 2)], for: .exposure)
check(props.hasColorGradeKeyframes, "打了曝光关键帧")
check(props.needsCustomCompositor, "调色关键帧会触发自绘合成器")
check(abs(props.resolvedGrade(at: 0).exposure + 2) < 1e-9, "t=0 取起点值")
check(abs(props.resolvedGrade(at: 2).exposure - 2) < 1e-9, "t=2 取终点值")
check(abs(props.resolvedGrade(at: 1).exposure) < 0.02, "t=1 中点插值到 0",
      "\(props.resolvedGrade(at: 1).exposure)")
check(abs(props.resolvedGrade(at: 5).exposure - 2) < 1e-9, "超出末端保持终点值")
// 没有关键帧的分量仍走静态值
check(abs(props.resolvedGrade(at: 1).saturation - 0.8) < 1e-9,
      "没打关键帧的分量保持静态值")

// 缓动：缓入时中点应该低于线性中点
var eased = ItemProperties()
eased.setKeyframes([Keyframe(time: 0, value: -2, easing: .easeIn),
                    Keyframe(time: 2, value: 2, easing: .linear)],
                   for: .exposure)
let easedMid = eased.resolvedGrade(at: 1).exposure
check(easedMid < -0.1, "缓入时中点比线性更低", "\(easedMid)")

// 多分量同时打
var multi = ItemProperties()
multi.setKeyframes([Keyframe(time: 0, value: 0), Keyframe(time: 2, value: 1)], for: .saturation)
multi.setKeyframes([Keyframe(time: 0, value: 0), Keyframe(time: 2, value: -1)], for: .temperature)
let mid = multi.resolvedGrade(at: 1)
check(abs(mid.saturation - 0.5) < 0.02, "饱和度中点插值", "\(mid.saturation)")
check(abs(mid.temperature + 0.5) < 0.02, "色温中点插值", "\(mid.temperature)")

// 夹取
var wild = ItemProperties()
wild.setKeyframes([Keyframe(time: 0, value: 99), Keyframe(time: 2, value: -99)], for: .exposure)
check(wild.resolvedGrade(at: 0).exposure <= ColorGrade.exposureRange.upperBound,
      "关键帧值超范围会被夹住", "\(wild.resolvedGrade(at: 0).exposure)")

// lerp
let lerped = ColorGrade.lerp(ColorGrade(exposure: -1, contrast: 0.5, saturation: 0, temperature: -1),
                             ColorGrade(exposure: 1, contrast: 1.5, saturation: 2, temperature: 1),
                             0.5)
check(abs(lerped.exposure) < 1e-9 && abs(lerped.contrast - 1) < 1e-9
      && abs(lerped.saturation - 1) < 1e-9 && abs(lerped.temperature) < 1e-9,
      "ColorGrade.lerp 逐分量插值")

// 采样点：RenderLayer
var layer = RenderLayer(trackID: 1, samples: [(0, 1, .identity), (2, 1, .identity)])
layer.grade = ColorGrade(exposure: 0)
check(abs(layer.gradeSample(at: 1).exposure) < 1e-9, "没有采样点时用静态值")
layer.gradeSamples = [(time: 0, grade: ColorGrade(exposure: -2)),
                      (time: 2, grade: ColorGrade(exposure: 2))]
check(abs(layer.gradeSample(at: 1).exposure) < 0.02, "采样点中点插值")
check(abs(layer.gradeSample(at: -5).exposure + 2) < 1e-9, "采样点左端夹住")
check(abs(layer.gradeSample(at: 9).exposure - 2) < 1e-9, "采样点右端夹住")

// 老项目 JSON 不受影响
let legacy = """
{"scale":1,"rotation":0,"opacity":1,"volume":1,"speed":1,"fadeIn":0,"fadeOut":0,
 "textContent":"","fontSize":32,"textColorHex":16777215,"textBoxOpacity":0.6,
 "textOffsetY":0.8,"textBold":true,
 "pip":{"widthRatio":0.3},"grade":{"exposure":0.2,"contrast":1,"saturation":1,"temperature":0}}
""".data(using: .utf8)!
if let decoded = try? JSONDecoder().decode(ItemProperties.self, from: legacy) {
    check(!decoded.hasColorGradeKeyframes, "老项目解码出没有调色关键帧")
    check(abs(decoded.resolvedGrade(at: 3).exposure - 0.2) < 1e-9, "老项目静态调色照常")
} else {
    check(false, "老项目 JSON 应该能解码")
}

// 关键帧往返
var roundTrip = ItemProperties()
roundTrip.setKeyframes([Keyframe(time: 0.5, value: 0.3, easing: .easeOut),
                        Keyframe(time: 1.5, value: -0.4)], for: .temperature)
if let data = try? JSONEncoder().encode(roundTrip),
   let back = try? JSONDecoder().decode(ItemProperties.self, from: data) {
    let list = back.keyframes(for: .temperature)
    check(list.count == 2, "调色关键帧能往返序列化", "\(list.count)")
    check(abs(list[0].value - 0.3) < 1e-9 && list[0].easing == .easeOut, "值 / 缓动都保留")
} else {
    check(false, "序列化往返失败")
}

// MARK: - 2. 真导出

let grayURL = try makeSolidVideo(path: "\(root)/gray.mov",
                                 size: CGSize(width: 1280, height: 720),
                                 seconds: 3, rgb: (0.5, 0.5, 0.5))
let redURL = try makeSolidVideo(path: "\(root)/red.mov",
                                size: CGSize(width: 1280, height: 720),
                                seconds: 3, rgb: (0.85, 0.1, 0.1))
let blueURL = try makeSolidVideo(path: "\(root)/blue.mov",
                                 size: CGSize(width: 640, height: 360),
                                 seconds: 3, rgb: (0.1, 0.2, 0.9))

print("\n=== 曝光关键帧：亮度随时间变 ===")
do {
    var clip = item("灰", url: grayURL, start: 0, duration: 2.5)
    clip.properties.setKeyframes([Keyframe(time: 0, value: -1.6),
                                  Keyframe(time: 2.5, value: 1.6)], for: .exposure)
    let build = try await CompositionBuilder.build(items: [clip],
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil,
          "调色关键帧挂上自绘合成器")
    let (ok, err) = await export(build, to: "\(root)/expo.mov")
    check(ok, "曝光关键帧能导出", err)

    if ok {
        var lumas: [Double] = []
        for t in [0.25, 1.25, 2.2] {
            if let cg = await frame(URL(fileURLWithPath: "\(root)/expo.mov"), at: t),
               let bmp = bitmap(cg) {
                lumas.append(pixel(bmp, 0.5, 0.5).luma)
            }
        }
        check(lumas.count == 3, "三帧都取到了", "\(lumas.count)")
        if lumas.count == 3 {
            print(String(format: "  亮度 %.3f → %.3f → %.3f", lumas[0], lumas[1], lumas[2]))
            check(lumas[0] < lumas[1] - 0.06, "前半段比中段暗", "\(lumas[0]) vs \(lumas[1])")
            check(lumas[1] < lumas[2] - 0.06, "中段比后半段暗", "\(lumas[1]) vs \(lumas[2])")
            check(lumas[0] < 0.45 && lumas[2] > 0.6, "两端明显分得开",
                  "\(lumas[0]) / \(lumas[2])")
        }
    }
} catch {
    check(false, "曝光关键帧路径不该抛错", "\(error)")
}

print("\n=== 饱和度关键帧：从灰到彩 ===")
do {
    var clip = item("红", url: redURL, start: 0, duration: 2.5)
    clip.properties.setKeyframes([Keyframe(time: 0, value: 0),
                                  Keyframe(time: 2.5, value: 1)], for: .saturation)
    let build = try await CompositionBuilder.build(items: [clip],
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/sat.mov")
    check(ok, "饱和度关键帧能导出", err)
    if ok,
       let cgA = await frame(URL(fileURLWithPath: "\(root)/sat.mov"), at: 0.25),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/sat.mov"), at: 2.2),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        check(a.isGray, "开头是灰的", a.text)
        check(b.isRed, "结尾是红的", b.text)
    }
} catch {
    check(false, "饱和度关键帧路径不该抛错", "\(error)")
}

print("\n=== 关键帧端点 == 静态调色的同值（两条路径一致） ===")
do {
    var keyed = item("红", url: redURL, start: 0, duration: 2)
    keyed.properties.setKeyframes([Keyframe(time: 0, value: 1.4),
                                   Keyframe(time: 2, value: 1.4)], for: .saturation)
    var plain = item("红", url: redURL, start: 0, duration: 2)
    plain.properties.grade.saturation = 1.4

    let buildA = try await CompositionBuilder.build(items: [keyed],
                                                    renderSize: CGSize(width: 1280, height: 720),
                                                    fps: 30)
    let buildB = try await CompositionBuilder.build(items: [plain],
                                                    renderSize: CGSize(width: 1280, height: 720),
                                                    fps: 30)
    let (okA, errA) = await export(buildA, to: "\(root)/eq-keyed.mov")
    let (okB, errB) = await export(buildB, to: "\(root)/eq-plain.mov")
    check(okA && okB, "两组都能导出", "\(errA) \(errB)")
    if okA && okB,
       let cgA = await frame(URL(fileURLWithPath: "\(root)/eq-keyed.mov"), at: 1.0),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/eq-plain.mov"), at: 1.0),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        let diff = max(abs(a.r - b.r), max(abs(a.g - b.g), abs(a.b - b.b)))
        check(diff < 0.02, "关键帧恒定值 == 静态调色", "\(a.text) vs \(b.text)")
    }
} catch {
    check(false, "等价性路径不该抛错", "\(error)")
}

print("\n=== 画中画的调色关键帧 ===")
do {
    var pip = PiPStyle()
    pip.widthRatio = 0.4
    pip.position = .center
    pip.margin = 0
    var overlay = item("画中画", url: blueURL, start: 0, duration: 2.5, lane: 1, pip: pip)
    overlay.properties.setKeyframes([Keyframe(time: 0, value: 0),
                                     Keyframe(time: 2.5, value: 1)], for: .saturation)
    let items = [item("主画面", url: redURL, start: 0, duration: 2.5), overlay]
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/pip.mov")
    check(ok, "画中画调色关键帧能导出", err)
    if ok,
       let cgA = await frame(URL(fileURLWithPath: "\(root)/pip.mov"), at: 0.25),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/pip.mov"), at: 2.2),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a = pixel(bmpA, 0.5, 0.5), b = pixel(bmpB, 0.5, 0.5)
        check(a.isGray, "画中画开头是灰的", a.text)
        check(b.isBlue, "画中画结尾是蓝的", b.text)
        check(pixel(bmpB, 0.05, 0.05).isRed, "主画面不受画中画调色影响",
              pixel(bmpB, 0.05, 0.05).text)
    }
} catch {
    check(false, "画中画调色关键帧不该抛错", "\(error)")
}

print("\n=== 转场：两层各自带调色关键帧 ===")
do {
    var a = item("A", url: grayURL, start: 0, duration: 2)
    a.properties.setKeyframes([Keyframe(time: 0, value: -1),
                               Keyframe(time: 2, value: -1)], for: .exposure)
    var b = item("B", url: grayURL, start: 2, duration: 2)
    b.transition = .crossDissolve
    b.transitionDuration = 0.6
    b.properties.setKeyframes([Keyframe(time: 0, value: 1),
                               Keyframe(time: 2, value: 1)], for: .exposure)
    let build = try await CompositionBuilder.build(items: [a, b],
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/trans.mov")
    check(ok, "转场 + 调色关键帧能导出", err)
    if ok,
       let cgA = await frame(URL(fileURLWithPath: "\(root)/trans.mov"), at: 1.0),
       let cgB = await frame(URL(fileURLWithPath: "\(root)/trans.mov"), at: 3.5),
       let bmpA = bitmap(cgA), let bmpB = bitmap(cgB) {
        let a1 = pixel(bmpA, 0.5, 0.5), b1 = pixel(bmpB, 0.5, 0.5)
        check(a1.luma < b1.luma - 0.15, "前段压暗、后段提亮",
              "\(a1.luma) vs \(b1.luma)")
    }
} catch {
    check(false, "转场路径不该抛错", "\(error)")
}

print("\n=== 预览：AVPlayerItem 能吃带调色关键帧的合成 ===")
do {
    var clip = item("灰", url: grayURL, start: 0, duration: 2)
    clip.properties.setKeyframes([Keyframe(time: 0, value: -1),
                                  Keyframe(time: 2, value: 1)], for: .exposure)
    let build = try await CompositionBuilder.build(items: [clip],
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
    check(got, "预览真的出帧了")
} catch {
    check(false, "预览路径不该抛错", "\(error)")
}

print("\n=== 导出耗时 ===")
do {
    func timed(keyed: Bool, path: String) async throws -> (Double, Bool) {
        var clip = item("灰", url: grayURL, start: 0, duration: 6)
        if keyed {
            clip.properties.setKeyframes([Keyframe(time: 0, value: -1),
                                          Keyframe(time: 3, value: 1),
                                          Keyframe(time: 6, value: -1)], for: .exposure)
        } else {
            clip.properties.grade.exposure = 0.5
        }
        let build = try await CompositionBuilder.build(items: [clip],
                                                       renderSize: CGSize(width: 1280, height: 720),
                                                       fps: 30)
        let begin = Date()
        let (ok, _) = await export(build, to: path)
        return (Date().timeIntervalSince(begin), ok)
    }
    let (plainTime, okA) = try await timed(keyed: false, path: "\(root)/perf-plain.mov")
    let (keyTime, okB) = try await timed(keyed: true, path: "\(root)/perf-keyed.mov")
    print(String(format: "  静态调色 %.2fs / 关键帧调色 %.2fs", plainTime, keyTime))
    check(okA && okB, "两组都能导出")
    check(keyTime < plainTime * 3, "关键帧没有把导出拖垮",
          String(format: "%.2fs vs %.2fs", keyTime, plainTime))
} catch {
    check(false, "耗时测试不该抛错", "\(error)")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed > 0 ? 1 : 0)
