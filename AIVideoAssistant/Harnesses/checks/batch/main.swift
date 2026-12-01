//
//  多选批量调色 / 外观：纯函数断言 + 真导出像素验证 + 撤销粒度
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

let root = "/tmp/aiva-pip/batch/work"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)

func clip(_ name: String, start: Double, duration: Double = 2,
          type: TimelineItemType = .video, lane: Int = 0) -> TimelineItem {
    var item = TimelineItem(type: type, name: name, startTime: start, duration: duration,
                            assetURL: URL(fileURLWithPath: "\(root)/\(name).mov"))
    item.trackLane = lane
    return item
}

// MARK: - 1. 能力判定

print("\n=== 能力判定 ===")

let v1 = clip("v1", start: 0, lane: 0)
let v2 = clip("v2", start: 0, lane: 1)
var ai = clip("ai", start: 0)
ai.type = .aiGenerated
let audio = clip("a", start: 0, type: .audio)
let sub = clip("s", start: 0, type: .subtitle)
let text = clip("t", start: 0, type: .text)

check(BatchEdit.canGrade(v1), "视频能调色")
check(BatchEdit.canGrade(ai), "AI 生成片段能调色")
check(!BatchEdit.canGrade(audio), "音频不能调色")
check(!BatchEdit.canGrade(sub), "字幕不能调色")
check(!BatchEdit.canGrade(text), "标题卡不能调色")

check(BatchEdit.canDecorate(v2), "画中画能改外观")
check(!BatchEdit.canDecorate(v1), "主画面不能改外观")
check(!BatchEdit.canDecorate(audio), "音频不能改外观")

// MARK: - 2. 批量调色：只动该动的

print("\n=== 批量调色：只动该动的 ===")

var a = clip("a", start: 0)
a.properties.grade = ColorGrade(exposure: 0.2, contrast: 1.3, saturation: 0.7, temperature: -0.3)
var b = clip("b", start: 2)
b.properties.grade = ColorGrade(exposure: -0.4, contrast: 0.9, saturation: 1.4, temperature: 0.5)
var c = clip("c", start: 4)
let untouched = clip("d", start: 6)

let items0 = [a, b, c, untouched]
let ids0: Set<UUID> = [a.id, b.id, c.id]

// 只拖曝光
let expo = BatchEdit.applyGrade(to: items0, ids: ids0) { $0.exposure = 0.8 }
check(expo.applied == 3, "三条都套用到了", "\(expo.applied)")
check(expo.changed, "内容有变化")
check(expo.skippedUnsupported == 0, "没选中的片段不计入任何计数", "\(expo.skippedUnsupported)")

check(near(expo.items[0].properties.grade.exposure, 0.8), "a 的曝光改成 0.8")
check(near(expo.items[1].properties.grade.exposure, 0.8), "b 的曝光改成 0.8")
check(near(expo.items[2].properties.grade.exposure, 0.8), "c 的曝光改成 0.8")

// 核心语义：只改曝光，别的分量必须保持各自原样
check(near(expo.items[0].properties.grade.contrast, 1.3), "a 的对比度没被抹平",
      "\(expo.items[0].properties.grade.contrast)")
check(near(expo.items[0].properties.grade.saturation, 0.7), "a 的饱和度没被抹平")
check(near(expo.items[1].properties.grade.contrast, 0.9), "b 的对比度没被抹平")
check(near(expo.items[1].properties.grade.temperature, 0.5), "b 的色温没被抹平")

// 没选中的一点不动
check(expo.items[3].properties.grade.isNeutral, "没选中的片段完全没动")

// 预设：整组赋值
let warm = ColorGrade.presets[1]
let preset = BatchEdit.applyGrade(to: items0, ids: ids0) { $0 = warm.grade }
check(preset.applied == 3, "预设套用到 3 条")
check(near(preset.items[0].properties.grade.temperature, warm.grade.temperature),
      "预设把 a 的色温改成暖调值")
check(near(preset.items[1].properties.grade.saturation, warm.grade.saturation),
      "预设把 b 的饱和度改成暖调值")

// 类型不支持：只选音频 / 字幕时全部跳过
let unsupported = BatchEdit.applyGrade(to: [audio, sub, v1], ids: [audio.id, sub.id]) { $0.exposure = 1 }
check(unsupported.applied == 0, "音频 / 字幕一条都没套用", "\(unsupported.applied)")
check(unsupported.skippedUnsupported == 2, "跳过 2 条不支持的", "\(unsupported.skippedUnsupported)")
check(!unsupported.changed, "没有变化")

// MARK: - 3. 带调色动画的片段被跳过

print("\n=== 带调色动画的片段被跳过 ===")

var animated = clip("anim", start: 0)
animated.properties.setKeyframes([Keyframe(time: 0, value: 0), Keyframe(time: 2, value: 1)],
                                 for: .exposure)
let plain = clip("plain", start: 2)

let mixed = BatchEdit.applyGrade(to: [animated, plain], ids: [animated.id, plain.id]) {
    $0.exposure = 0.5
}
check(mixed.applied == 1, "只套用到没有动画的那条", "\(mixed.applied)")
check(mixed.skippedAnimated == 1, "带动画的被跳过并计数", "\(mixed.skippedAnimated)")
check(mixed.items[0].properties.hasColorGradeKeyframes, "被跳过的那条关键帧还在")
check(mixed.items[0].properties.grade.isNeutral, "被跳过的那条静态值没被改")
check(near(mixed.items[1].properties.grade.exposure, 0.5), "静态那条改到了")

// MARK: - 4. 夹取 / changed 语义

print("\n=== 夹取与 changed ===")

let wild = BatchEdit.applyGrade(to: [plain], ids: [plain.id]) { $0.exposure = 99 }
check(wild.items[0].properties.grade.exposure <= ColorGrade.exposureRange.upperBound,
      "超范围值被夹住", "\(wild.items[0].properties.grade.exposure)")
check(wild.changed, "夹取后仍算变化")

var already = clip("already", start: 0)
already.properties.grade = ColorGrade(exposure: 0.5)
let same = BatchEdit.applyGrade(to: [already], ids: [already.id]) { $0.exposure = 0.5 }
check(same.applied == 1, "同值也算套用（界面要报条数）")
check(!same.changed, "同值时 changed = false（不压撤销快照）")

let noSelection = BatchEdit.applyGrade(to: [v1], ids: []) { $0.exposure = 1 }
check(noSelection.applied == 0 && !noSelection.changed, "空选择什么都不做")

// MARK: - 5. 公共值（混合判定）

print("\n=== 公共值 / 混合 ===")

check(BatchEdit.commonValue([0.2, 0.2, 0.2]) != nil, "三个一样 → 有公共值")
check(BatchEdit.commonValue([0.2, 0.5]) == nil, "有一个不同 → nil（混合）")
check(BatchEdit.commonValue([0.2, 0.202]) != nil, "容差内的抖动不算混合")
check(BatchEdit.commonValue([]) == nil, "空数组 → nil")

let sameGrades = [clip("x", start: 0), clip("y", start: 2)]
check(BatchEdit.commonGrade(of: sameGrades) != nil, "都没调色 → 公共值是中性")

var g1 = clip("g1", start: 0)
g1.properties.grade = ColorGrade(exposure: 0.3)
var g2 = clip("g2", start: 2)
g2.properties.grade = ColorGrade(exposure: 0.3)
check(BatchEdit.commonGrade(of: [g1, g2]) != nil, "两条同色温 → 公共值存在")

var g3 = clip("g3", start: 4)
g3.properties.grade = ColorGrade(exposure: 0.9)
check(BatchEdit.commonGrade(of: [g1, g2, g3]) == nil, "有一条不同 → 混合")

// 音频不该把公共值拉成 nil
check(BatchEdit.commonGrade(of: [g1, g2, audio]) != nil, "音频不参与公共值计算")

var p1 = clip("p1", start: 0, lane: 1)
var p2 = clip("p2", start: 0, lane: 1)
p1.properties.pip.cornerRadius = 0.1
p2.properties.pip.cornerRadius = 0.1
check(BatchEdit.commonPiP([p1, p2], \.cornerRadius) != nil, "两个画中画圆角相同 → 公共值")
p2.properties.pip.cornerRadius = 0.3
check(BatchEdit.commonPiP([p1, p2], \.cornerRadius) == nil, "圆角不同 → 混合")
check(BatchEdit.commonPiPColor([p1, p2]) == 0xFFFFFF, "描边色都还是默认白")

// MARK: - 6. 清掉调色动画：把播放头那一帧留下来

print("\n=== 清掉调色动画 ===")

var ramp = clip("ramp", start: 1.0, duration: 2.0)
ramp.properties.setKeyframes([Keyframe(time: 0, value: -1),
                              Keyframe(time: 2, value: 1)], for: .exposure)
ramp.properties.setKeyframes([Keyframe(time: 0, value: 1),
                              Keyframe(time: 2, value: 0)], for: .saturation)

// 播放头在 2.0s = 片段内 1.0s → 曝光 0，饱和 0.5
let cleared = BatchEdit.clearGradeKeyframes(to: [ramp], ids: [ramp.id], playhead: 2.0)
check(cleared.applied == 1, "清掉 1 条")
check(!cleared.items[0].properties.hasColorGradeKeyframes, "关键帧真的没了")
check(near(cleared.items[0].properties.grade.exposure, 0, 0.03),
      "曝光留下播放头那一帧的值 0", "\(cleared.items[0].properties.grade.exposure)")
check(near(cleared.items[0].properties.grade.saturation, 0.5, 0.03),
      "饱和留下播放头那一帧的值 0.5", "\(cleared.items[0].properties.grade.saturation)")

// 播放头在片段之前 → 取首帧；在片段之后 → 取末帧（都是「最近的那一端」）
let clearedBefore = BatchEdit.clearGradeKeyframes(to: [ramp], ids: [ramp.id], playhead: 0)
check(near(clearedBefore.items[0].properties.grade.exposure, -1, 0.03),
      "播放头在片段之前时取首帧", "\(clearedBefore.items[0].properties.grade.exposure)")

let clearedAfter = BatchEdit.clearGradeKeyframes(to: [ramp], ids: [ramp.id], playhead: 99)
check(near(clearedAfter.items[0].properties.grade.exposure, 1, 0.03),
      "播放头在片段之后时取末帧", "\(clearedAfter.items[0].properties.grade.exposure)")

// 没有动画的片段不动
let clearedNone = BatchEdit.clearGradeKeyframes(to: [plain], ids: [plain.id], playhead: 0)
check(clearedNone.applied == 0, "没有动画的片段不计入")
check(!clearedNone.changed, "没有动画时不算变化")

// MARK: - 7. 批量外观

print("\n=== 批量外观 ===")

let deco = BatchEdit.applyDecoration(to: [p1, p2, v1, audio],
                                     ids: [p1.id, p2.id, v1.id, audio.id]) {
    $0.cornerRadius = 0.2
}
check(deco.applied == 2, "只套用到两个画中画", "\(deco.applied)")
check(deco.skippedUnsupported == 2, "主画面和音频被跳过", "\(deco.skippedUnsupported)")
check(near(deco.items[0].properties.pip.cornerRadius, 0.2), "画中画圆角改到了")
check(near(deco.items[1].properties.pip.cornerRadius, 0.2), "第二个画中画也改到了")
check(near(deco.items[2].properties.pip.cornerRadius, 0), "主画面圆角没动")
check(deco.items[0].properties.pip.hasDecoration, "改完触发自绘合成器")
check(deco.items[0].properties.needsCustomCompositor, "needsCustomCompositor 跟着变 true")

// 夹取
let decoWild = BatchEdit.applyDecoration(to: [p1], ids: [p1.id]) { $0.cornerRadius = 9 }
check(decoWild.items[0].properties.pip.cornerRadius <= PiPStyle.cornerRange.upperBound,
      "圆角超范围被夹住", "\(decoWild.items[0].properties.pip.cornerRadius)")

// 投影预设
let shadowed = BatchEdit.applyDecoration(to: [p1], ids: [p1.id]) {
    $0.shadowRadius = 0.14
    $0.shadowOffset = 0.07
}
check(shadowed.items[0].properties.pip.hasShadow, "批量开投影")

// MARK: - 8. 计数

print("\n=== 计数 ===")

let mixedBag = [v1, v2, ai, audio, sub, text]
check(BatchEdit.countGradeable(mixedBag) == 3, "可调色 3 条", "\(BatchEdit.countGradeable(mixedBag))")
check(BatchEdit.countDecoratable(mixedBag) == 1, "可改外观 1 条")
check(BatchEdit.countAnimatedGrade([ramp, plain]) == 1, "带调色动画 1 条")

// MARK: - 9. 序列化往返

print("\n=== 序列化往返 ===")

var roundTrip = clip("rt", start: 0)
roundTrip.properties.grade = ColorGrade.presets[2].grade
roundTrip.properties.pip.cornerRadius = 0.16
let data = try JSONEncoder().encode(roundTrip)
let back = try JSONDecoder().decode(TimelineItem.self, from: data)
check(back.properties.grade.isClose(to: roundTrip.properties.grade), "调色往返一致")
check(near(back.properties.pip.cornerRadius, 0.16), "圆角往返一致")

// MARK: - 10. 撤销粒度（一次批量 = 一步）

print("\n=== 撤销粒度 ===")

var undoOK = false
var undoDetail = ""
await MainActor.run {
    let state = AppState.shared
    var m1 = clip("m1", start: 0)
    m1.properties.grade = ColorGrade(exposure: 0.1)
    var m2 = clip("m2", start: 2)
    m2.properties.grade = ColorGrade(exposure: 0.2)
    state.timeline = [m1, m2]
    state.selectedItemIDs = [m1.id, m2.id]

    let before = state.timeline.map { $0.properties.grade.exposure }
    let result = state.batchGrade { $0.exposure = 1.0 }
    let after = state.timeline.map { $0.properties.grade.exposure }
    let appliedAll = near(after[0], 1.0) && near(after[1], 1.0)

    state.undo()
    let undone = state.timeline.map { $0.properties.grade.exposure }

    undoOK = result.applied == 2
        && appliedAll
        && near(undone[0], before[0]) && near(undone[1], before[1])
    undoDetail = "applied=\(result.applied) after=\(after) undone=\(undone) before=\(before)"
}
check(undoOK, "一次批量只占一步撤销，撤销后两条都回到原值", undoDetail)

var noSnapshotOK = false
await MainActor.run {
    let state = AppState.shared
    var n1 = clip("n1", start: 0)
    n1.properties.grade = ColorGrade(exposure: 0.5)
    state.timeline = [n1]
    state.selectedItemIDs = [n1.id]
    let depthBefore = state.canUndo
    state.batchGrade { $0.exposure = 0.5 }   // 同值，不该压快照
    noSnapshotOK = (state.canUndo == depthBefore)
}
check(noSnapshotOK, "同值批量不往撤销栈里塞空记录")

// MARK: - 11. 真导出：批量调色只影响选中的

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

print("\n=== 真导出：批量暖调只影响选中的两条 ===")

do {
    let gray = try makeSolidVideo(path: "\(root)/gray.mov",
                                  size: CGSize(width: 1280, height: 720),
                                  seconds: 3, rgb: (0.5, 0.5, 0.5))
    func solid(_ name: String, start: Double) -> TimelineItem {
        var c = TimelineItem(type: .video, name: name, startTime: start,
                             duration: 1.0, assetURL: gray)
        c.trackLane = 0
        c.properties.fadeIn = 0
        c.properties.fadeOut = 0
        return c
    }
    let s0 = solid("s0", start: 0)
    let s1 = solid("s1", start: 1)
    let s2 = solid("s2", start: 2)

    // 选首尾两条，中间那条不动
    let warmPreset = ColorGrade.presets[1]
    let applied = BatchEdit.applyGrade(to: [s0, s1, s2], ids: [s0.id, s2.id]) { $0 = warmPreset.grade }
    check(applied.applied == 2, "导出前套用 2 条", "\(applied.applied)")

    let build = try await CompositionBuilder.build(items: applied.items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    check(build.videoComposition?.customVideoCompositorClass != nil,
          "批量调色后挂上自绘合成器")

    let (ok, err) = await export(build, to: "\(root)/batch.mov")
    check(ok, "批量调色能导出", err)

    if ok {
        var samples: [RGB] = []
        for t in [0.5, 1.5, 2.5] {
            if let cg = await frame(URL(fileURLWithPath: "\(root)/batch.mov"), at: t),
               let bmp = bitmap(cg) {
                samples.append(pixel(bmp, 0.5, 0.5))
            }
        }
        check(samples.count == 3, "三帧都取到", "\(samples.count)")
        if samples.count == 3 {
            print("  0.5s \(samples[0].text) / 1.5s \(samples[1].text) / 2.5s \(samples[2].text)")
            check(samples[0].r - samples[0].b > 0.03, "第一段变暖（红多于蓝）", samples[0].text)
            check(samples[2].r - samples[2].b > 0.03, "第三段变暖", samples[2].text)
            check(abs(samples[1].r - samples[1].b) < 0.02, "没选中的中间段仍是中性灰",
                  samples[1].text)
            check(samples[0].r - samples[1].r > 0.02, "选中段比没选中段更红",
                  "\(samples[0].r) vs \(samples[1].r)")
        }
    }
} catch {
    check(false, "批量调色导出路径不该抛错", "\(error)")
}

print("\n=== 真导出：批量外观（圆角） ===")

do {
    let blue = try makeSolidVideo(path: "\(root)/blue.mov",
                                  size: CGSize(width: 640, height: 360),
                                  seconds: 2, rgb: (0.1, 0.2, 0.9))
    var overlay = TimelineItem(type: .video, name: "pip", startTime: 0,
                               duration: 2, assetURL: blue)
    overlay.trackLane = 1
    overlay.properties.pip.widthRatio = 0.5
    overlay.properties.pip.freeOrigin = nil
    overlay.properties.fadeIn = 0
    overlay.properties.fadeOut = 0

    let decoResult = BatchEdit.applyDecoration(to: [overlay], ids: [overlay.id]) {
        $0.cornerRadius = 0.3
    }
    check(decoResult.changed, "批量外观有变化")

    let build = try await CompositionBuilder.build(items: decoResult.items,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let (ok, err) = await export(build, to: "\(root)/deco.mov")
    check(ok, "批量外观能导出", err)

    if ok, let cg = await frame(URL(fileURLWithPath: "\(root)/deco.mov"), at: 0.5),
       let bmp = bitmap(cg) {
        // 画中画在右下角，占宽 50% → 右边界 96.5%，角落是圆的
        let center = pixel(bmp, 0.75, 0.75)
        let corner = pixel(bmp, 0.965, 0.965)
        print("  中心 \(center.text) / 右下角 \(corner.text)")
        check(center.b > 0.5, "画中画中心还是蓝的", center.text)
        check(corner.luma < 0.12, "圆角把右下角裁掉了（黑）", corner.text)
    }
} catch {
    check(false, "批量外观导出路径不该抛错", "\(error)")
}

// MARK: - 12. 耗时

print("\n=== 耗时 ===")

let t0 = Date()
_ = BatchEdit.applyGrade(to: items0, ids: ids0) { $0.exposure = 0.3 }
let elapsed = Date().timeIntervalSince(t0)
check(elapsed < 0.05, "一次批量 4 条 < 50ms", String(format: "%.4fs", elapsed))
print(String(format: "  4 条批量调色 %.4fs", elapsed))

// MARK: - 汇总

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
