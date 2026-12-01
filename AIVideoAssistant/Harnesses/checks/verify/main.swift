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

let dir = "/tmp/aiva-pip/verify"
let renderSize = ExportResolution.r720p.size   // 1280×720
let settings = ExportSettings(resolution: .r720p, fps: 30)

var finished = false

Task {
    defer { finished = true }

    let baseURL = try! makeSolidVideo(path: "\(dir)/base.mov", size: CGSize(width: 640, height: 360),
                                      seconds: 5, rgb: (0.15, 0.35, 0.85))
    let pipURL = try! makeSolidVideo(path: "\(dir)/pip.mov", size: CGSize(width: 320, height: 180),
                                     seconds: 5, rgb: (0.90, 0.75, 0.10))
    let greenURL = try! makeSolidVideo(path: "\(dir)/green.mov", size: CGSize(width: 640, height: 360),
                                       seconds: 5, rgb: (0.10, 0.80, 0.30))

    // ─────────────────────────────────────────────
    print("\n【1】pipRect 几何")
    // ─────────────────────────────────────────────
    var style = PiPStyle()
    style.widthRatio = 0.32
    style.margin = 0.03
    style.position = .bottomTrailing
    let source = CGSize(width: 320, height: 180)

    let br = CompositionBuilder.pipRect(naturalSize: source, renderSize: renderSize, style: style)
    check(near(br.width, 409.6, 0.6), "宽度 = 画幅宽 × 32%", "\(br.width)")
    check(near(br.height, 230.4, 0.6), "高度按素材比例算", "\(br.height)")
    check(near(br.maxX, 1280 - 38.4, 0.6), "右下角贴右边留白", "\(br.maxX)")
    check(near(br.maxY, 720 - 38.4, 0.6), "右下角贴底边留白", "\(br.maxY)")

    style.position = .topLeading
    let tl = CompositionBuilder.pipRect(naturalSize: source, renderSize: renderSize, style: style)
    check(near(tl.minX, 38.4, 0.6) && near(tl.minY, 38.4, 0.6), "左上角贴边留白", "\(tl.origin)")

    style.position = .topTrailing
    let tr = CompositionBuilder.pipRect(naturalSize: source, renderSize: renderSize, style: style)
    check(near(tr.maxX, 1280 - 38.4, 0.6) && near(tr.minY, 38.4, 0.6), "右上角", "\(tr.origin)")

    style.position = .bottomLeading
    let bl = CompositionBuilder.pipRect(naturalSize: source, renderSize: renderSize, style: style)
    check(near(bl.minX, 38.4, 0.6) && near(bl.maxY, 720 - 38.4, 0.6), "左下角", "\(bl.origin)")

    style.position = .center
    let ct = CompositionBuilder.pipRect(naturalSize: source, renderSize: renderSize, style: style)
    check(near(ct.midX, 640, 0.6) && near(ct.midY, 360, 0.6), "居中", "\(ct.origin)")

    // 竖屏素材：高度按自身比例放大，不被画幅比例带跑
    let portrait = CompositionBuilder.pipRect(naturalSize: CGSize(width: 180, height: 320),
                                              renderSize: renderSize, style: style)
    check(near(portrait.height / portrait.width, 320.0 / 180.0, 0.01), "竖屏素材保持竖屏比例",
          "\(portrait.width)×\(portrait.height)")

    // 竖屏素材开到 70% 宽时必须被等比缩到画幅内，不能顶出画面
    var tall = PiPStyle()
    tall.widthRatio = 0.70
    tall.margin = 0.03
    tall.position = .bottomTrailing
    let tallRect = CompositionBuilder.pipRect(naturalSize: CGSize(width: 180, height: 320),
                                              renderSize: renderSize, style: tall)
    check(tallRect.maxY <= renderSize.height + 0.5 && tallRect.minY >= -0.5,
          "竖屏大画中画不超出画幅高度", "y \(tallRect.minY)…\(tallRect.maxY)")
    check(tallRect.maxX <= renderSize.width + 0.5 && tallRect.minX >= -0.5,
          "竖屏大画中画不超出画幅宽度", "x \(tallRect.minX)…\(tallRect.maxX)")
    check(near(tallRect.height / tallRect.width, 320.0 / 180.0, 0.01), "缩放后比例仍然正确")

    // 越界数值要夹住
    style.widthRatio = 5
    style.margin = -3
    let clamped = CompositionBuilder.pipRect(naturalSize: source, renderSize: renderSize, style: style)
    check(near(clamped.width, renderSize.width * PiPStyle.widthRange.upperBound, 1.0),
          "宽度超上限被夹到 75%", "\(clamped.width)")
    check(clamped.minX >= 0 && clamped.minY >= 0, "负留白被夹到 0")

    // 非法尺寸退回零矩形，别把 NaN 传进 transform
    let invalid = CompositionBuilder.pipRect(naturalSize: .zero, renderSize: renderSize, style: style)
    check(invalid == .zero, "非法素材尺寸返回 .zero")

    // ─────────────────────────────────────────────
    print("\n【2】PiPStyle 存档兼容")
    // ─────────────────────────────────────────────
    let legacyJSON = """
    {"scale":1,"rotation":0,"opacity":1,"volume":1,"speed":1,"fadeIn":0.5,"fadeOut":0.5,
     "textContent":"","fontSize":28,"textColorHex":16777215,"textBoxOpacity":0.42,
     "textOffsetY":0.12,"textBold":true,"keyframes":{}}
    """
    let decoded = try! JSONDecoder().decode(ItemProperties.self, from: Data(legacyJSON.utf8))
    check(decoded.pip.widthRatio == 0.32, "旧存档缺 pip 字段时用默认 32%")
    check(decoded.pip.position == .bottomTrailing, "旧存档默认右下角")

    var custom = PiPStyle()
    custom.widthRatio = 0.5
    custom.position = .topLeading
    custom.margin = 0.05
    let roundTrip = try! JSONDecoder().decode(PiPStyle.self,
                                              from: try! JSONEncoder().encode(custom))
    check(roundTrip == custom, "PiPStyle 编解码往返一致")

    // ─────────────────────────────────────────────
    print("\n【3】真导出：画中画只在自身区间出现")
    // ─────────────────────────────────────────────
    var pipStyle = PiPStyle()
    pipStyle.widthRatio = 0.32
    pipStyle.position = .bottomTrailing
    let items3 = [
        item("底", url: baseURL, start: 0, duration: 4),
        item("画中画", url: pipURL, start: 1, duration: 1, lane: 1, pip: pipStyle)
    ]
    do {
        let build = try await CompositionBuilder.build(items: items3,
                                                       renderSize: renderSize,
                                                       fps: 30)
        let (ok, message) = await export(build, to: "\(dir)/out-basic.mov")
        check(ok, "导出成功", message)
        if ok {
            let out = URL(fileURLWithPath: "\(dir)/out-basic.mov")
            let inPip = await sample(out, at: 1.5, x: 0.81, y: 0.79)
            let outside = await sample(out, at: 1.5, x: 0.15, y: 0.15)
            let before = await sample(out, at: 0.5, x: 0.81, y: 0.79)
            let after = await sample(out, at: 2.5, x: 0.81, y: 0.79)
            let farAfter = await sample(out, at: 3.5, x: 0.81, y: 0.79)

            check(inPip?.isYellow == true, "1.5s 画中画位置是黄的", inPip?.text ?? "nil")
            check(outside?.isBlue == true, "1.5s 画中画之外是主画面", outside?.text ?? "nil")
            check(before?.isBlue == true, "0.5s（画中画之前）该位置是主画面", before?.text ?? "nil")
            check(after?.isBlue == true, "2.5s（画中画之后）不残留末帧", after?.text ?? "nil")
            check(farAfter?.isBlue == true, "3.5s 片尾附近不残留末帧", farAfter?.text ?? "nil")

            // 淡入淡出关掉时，画中画起点必须是硬切（第一帧就实心）
            let firstFrame = await sample(out, at: 1.02, x: 0.81, y: 0.79)
            let lastFrame = await sample(out, at: 1.97, x: 0.81, y: 0.79)
            check(firstFrame?.isYellow == true, "画中画起点第一帧就是实心（硬切）", firstFrame?.text ?? "nil")
            check(lastFrame?.isYellow == true, "画中画结尾前一帧仍是实心", lastFrame?.text ?? "nil")
        }
    } catch {
        check(false, "基础场景构建失败", "\(error)")
    }

    // ─────────────────────────────────────────────
    print("\n【4】真导出：换位置 / 换尺寸")
    // ─────────────────────────────────────────────
    do {
        var s = PiPStyle()
        s.widthRatio = 0.25
        s.position = .topLeading
        let items4 = [
            item("底", url: baseURL, start: 0, duration: 3),
            item("画中画", url: pipURL, start: 0.5, duration: 1.5, lane: 1, pip: s)
        ]
        let build = try await CompositionBuilder.build(items: items4, renderSize: renderSize, fps: 30)
        let (ok, message) = await export(build, to: "\(dir)/out-corner.mov")
        check(ok, "左上角画中画导出成功", message)
        if ok {
            let out = URL(fileURLWithPath: "\(dir)/out-corner.mov")
            let corner = await sample(out, at: 1.0, x: 0.12, y: 0.12)
            let bottom = await sample(out, at: 1.0, x: 0.81, y: 0.79)
            check(corner?.isYellow == true, "左上角位置是画中画", corner?.text ?? "nil")
            check(bottom?.isBlue == true, "右下角恢复成主画面", bottom?.text ?? "nil")
        }
    } catch {
        check(false, "换位置场景构建失败", "\(error)")
    }

    // ─────────────────────────────────────────────
    print("\n【5】真导出：主画面是转场 + 画中画横跨转场")
    // ─────────────────────────────────────────────
    do {
        var a = item("前", url: baseURL, start: 0, duration: 2)
        a.transition = .none
        var b = item("后", url: greenURL, start: 2, duration: 2)
        b.transition = .crossDissolve
        b.transitionDuration = 0.6
        var s = PiPStyle()
        s.widthRatio = 0.3
        s.position = .bottomTrailing
        // 画中画正好压住转场区间，最考验指令切分
        let overlay = item("画中画", url: pipURL, start: 1.5, duration: 1.0, lane: 1, pip: s)
        let build = try await CompositionBuilder.build(items: [a, b, overlay],
                                                       renderSize: renderSize,
                                                       fps: 30)
        let (ok, message) = await export(build, to: "\(dir)/out-transition.mov")
        check(ok, "画中画横跨转场仍能导出（不再 -11841）", message)
        if ok {
            let out = URL(fileURLWithPath: "\(dir)/out-transition.mov")
            let during = await sample(out, at: 1.8, x: 0.81, y: 0.79)
            let afterPip = await sample(out, at: 3.0, x: 0.81, y: 0.79)
            check(during?.isYellow == true, "转场区间内画中画仍在最上层", during?.text ?? "nil")
            // 画中画结束后该位置应是绿色主画面（第二段），不能再是黄的
            check(afterPip?.isYellow == false, "画中画结束后不再残留", afterPip?.text ?? "nil")
        }
    } catch {
        check(false, "转场场景构建失败", "\(error)")
    }

    // ─────────────────────────────────────────────
    print("\n【6】真导出：只有画中画，没有主画面")
    // ─────────────────────────────────────────────
    do {
        var s = PiPStyle()
        s.widthRatio = 0.4
        s.position = .center
        let only = [item("画中画", url: pipURL, start: 0, duration: 2, lane: 1, pip: s)]
        let build = try await CompositionBuilder.build(items: only, renderSize: renderSize, fps: 30)
        let (ok, message) = await export(build, to: "\(dir)/out-only-pip.mov")
        check(ok, "只有画中画也能导出", message)
        if ok {
            let out = URL(fileURLWithPath: "\(dir)/out-only-pip.mov")
            let center = await sample(out, at: 1.0, x: 0.5, y: 0.5)
            let edge = await sample(out, at: 1.0, x: 0.05, y: 0.05)
            check(center?.isYellow == true, "画中画在画面中央", center?.text ?? "nil")
            check(edge?.isBlack == true, "背景是真黑，不是绿", edge?.text ?? "nil")
        }
    } catch {
        check(false, "只有画中画场景构建失败", "\(error)")
    }

    // ─────────────────────────────────────────────
    print("\n【7】真导出：画中画带缩放关键帧")
    // ─────────────────────────────────────────────
    do {
        var s = PiPStyle()
        s.widthRatio = 0.2
        s.position = .bottomTrailing
        var clip = item("画中画", url: pipURL, start: 1, duration: 2, lane: 1, pip: s)
        clip.properties.keyframes["scale"] = [
            Keyframe(time: 0, value: 1.0),
            Keyframe(time: 2, value: 2.0)
        ]
        let items7 = [item("底", url: baseURL, start: 0, duration: 4), clip]
        let build = try await CompositionBuilder.build(items: items7, renderSize: renderSize, fps: 30)
        let (ok, message) = await export(build, to: "\(dir)/out-keyframe.mov")
        check(ok, "缩放关键帧的画中画能导出", message)
    } catch {
        check(false, "关键帧场景构建失败", "\(error)")
    }

    // ─────────────────────────────────────────────
    print("\n【8】指令不变量：铺满 + 不重叠")
    // ─────────────────────────────────────────────
    do {
        var s = PiPStyle()
        s.widthRatio = 0.3
        let items8 = [
            item("底1", url: baseURL, start: 0, duration: 2),
            item("底2", url: pipURL, start: 2, duration: 2),
            item("画中画A", url: pipURL, start: 0.7, duration: 0.9, lane: 1, pip: s),
            item("画中画B", url: baseURL, start: 2.4, duration: 1.2, lane: 1, pip: s)
        ]
        let build = try await CompositionBuilder.build(items: items8, renderSize: renderSize, fps: 30)
        guard let vc = build.videoComposition else {
            check(false, "应该产出 videoComposition")
            return
        }
        var cursor = CMTime.zero
        var contiguous = true
        var noOverlap = true
        for instruction in vc.instructions {
            if instruction.timeRange.start != cursor { contiguous = false }
            if instruction.timeRange.duration <= .zero { noOverlap = false }
            cursor = instruction.timeRange.end
        }
        check(contiguous, "指令首尾相接，无缝隙无重叠")
        check(noOverlap, "没有零长度指令")
        check(cursor == build.composition.duration, "末条指令终点 == 合成时长",
              "\(cursor.value)/\(cursor.timescale) vs \(build.composition.duration.value)/\(build.composition.duration.timescale)")

        // 每条指令的图层数 = 相交的画中画数量 + 1（主画面）+ 1（垫底黑底轨）
        let ranges: [(Double, Double)] = [(0.7, 1.6), (2.4, 3.6)]
        var layerCountOK = true
        var detail = ""
        for instruction in vc.instructions {
            guard let mutable = instruction as? AVMutableVideoCompositionInstruction else { continue }
            let lo = CMTimeGetSeconds(instruction.timeRange.start)
            let hi = CMTimeGetSeconds(instruction.timeRange.end)
            let expected = ranges.filter { $0.1 > lo + 0.0005 && $0.0 < hi - 0.0005 }.count + 2
            if mutable.layerInstructions.count != expected {
                layerCountOK = false
                detail += String(format: "[%.2f,%.2f] 期望 %d 层实得 %d 层 ",
                                 lo, hi, expected, mutable.layerInstructions.count)
            }
        }
        check(layerCountOK, "每条指令的图层数都对得上", detail)

        // 有画中画的指令里，最前面那层必须来自画中画轨，不能是主画面 A/B
        let videoTrackIDs = build.composition.tracks(withMediaType: .video).map(\.trackID)
        let mainIDs = Set(videoTrackIDs.prefix(2))
        var pipOnTop = true
        for instruction in vc.instructions {
            guard let mutable = instruction as? AVMutableVideoCompositionInstruction,
                  mutable.layerInstructions.count >= 2,
                  let first = mutable.layerInstructions.first else { continue }
            if mainIDs.contains(first.trackID) { pipOnTop = false }
        }
        check(pipOnTop, "画中画图层叠在指令最前面")
    } catch {
        check(false, "不变量场景构建失败", "\(error)")
    }

    // ─────────────────────────────────────────────
    print("\n【9】导出前体检：画中画相关")
    // ─────────────────────────────────────────────
    do {
        var s = PiPStyle()
        s.widthRatio = 0.3
        let main = item("主", url: baseURL, start: 0, duration: 2)
        let pipClip = item("画中画", url: pipURL, start: 0.5, duration: 1, lane: 1, pip: s)
        let assets: [String: PreflightCheck.AssetInfo] = [
            baseURL.standardizedFileURL.path: .init(duration: 5, naturalSize: CGSize(width: 640, height: 360)),
            pipURL.standardizedFileURL.path: .init(duration: 5, naturalSize: CGSize(width: 320, height: 180))
        ]
        let report = PreflightCheck.inspect(items: [main, pipClip],
                                            settings: settings,
                                            assets: assets,
                                            fileExists: { _ in true })
        check(!report.issues.contains { $0.title.contains("重叠") },
              "V1 与 V2 同时有画面不算重叠", report.issues.map(\.title).joined(separator: " / "))
        check(!report.blocksExport, "画中画不产生阻断性问题",
              report.issues.filter { $0.severity == .error }.map(\.title).joined(separator: " / "))

        // 画中画压在黑场上
        let lonely = PreflightCheck.inspect(items: [pipClip],
                                            settings: settings,
                                            assets: assets,
                                            fileExists: { _ in true })
        check(lonely.issues.contains { $0.title.contains("下面没有主画面") }, "画中画下面没主画面会提示")
        check(lonely.issues.contains { $0.title.contains("V1 主画面是空的") }, "只剩画中画时提示主画面为空")

        // 太小
        var tiny = PiPStyle()
        tiny.widthRatio = 0.12
        let tinyClip = item("小画中画", url: pipURL, start: 0.5, duration: 1, lane: 1, pip: tiny)
        let tinyReport = PreflightCheck.inspect(items: [main, tinyClip],
                                                settings: settings,
                                                assets: assets,
                                                fileExists: { _ in true })
        check(tinyReport.issues.contains { $0.title.contains("画中画偏小") }, "画中画过小会提示")

        // 画中画不参与转场诊断
        var withTransition = pipClip
        withTransition.transition = .crossDissolve
        let transitionReport = PreflightCheck.inspect(items: [main, withTransition],
                                                      settings: settings,
                                                      assets: assets,
                                                      fileExists: { _ in true })
        check(!transitionReport.issues.contains { $0.title.contains("转场不会生效") },
              "画中画的转场不参与诊断")
    }

    // ─────────────────────────────────────────────
    print("\n【10】轨道层号命名")
    // ─────────────────────────────────────────────
    check(TimelineItem.laneCount(for: .video) == 2, "视频支持两层")
    check(TimelineItem.laneName(for: .video, lane: 0) == "V1", "视频第一层叫 V1")
    check(TimelineItem.laneName(for: .video, lane: 1) == "V2", "视频第二层叫 V2")
    check(TimelineItem.laneName(for: .audio, lane: 1) == "A2", "音频第二层叫 A2")
    let overlayItem = item("x", url: pipURL, start: 0, duration: 1, lane: 1)
    check(overlayItem.isOverlay, "V2 上的视频片段识别为画中画")
    let mainItem = item("y", url: pipURL, start: 0, duration: 1, lane: 0)
    check(!mainItem.isOverlay, "V1 上的视频片段不是画中画")
    var audioItem = TimelineItem(type: .audio, name: "a", startTime: 0, duration: 1, assetURL: pipURL)
    audioItem.trackLane = 1
    check(!audioItem.isOverlay, "音频第二层不是画中画")

    print("\n────────────────────────────")
    print("通过 \(passed) 条，失败 \(failed) 条")
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
