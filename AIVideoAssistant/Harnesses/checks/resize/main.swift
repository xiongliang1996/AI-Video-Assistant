//
//  v1.23.0 画中画自由位置：坐标换算断言 + 真导出像素验证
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
    clip.properties.fadeIn = 0
    clip.properties.fadeOut = 0
    return clip
}

let dir = "/tmp/aiva-pip/resize"
let renderSize = ExportResolution.r720p.size   // 1280×720

var finished = false

Task {
    defer { finished = true }

    let baseURL = try! makeSolidVideo(path: "\(dir)/base.mov", size: CGSize(width: 640, height: 360),
                                      seconds: 5, rgb: (0.15, 0.35, 0.85))
    let pipURL = try! makeSolidVideo(path: "\(dir)/pip.mov", size: CGSize(width: 320, height: 180),
                                     seconds: 5, rgb: (0.90, 0.75, 0.10))
    let source = CGSize(width: 320, height: 180)
    let aspect = source.width / source.height

    func makeStyle(_ x: Double, _ y: Double, width: Double = 0.32) -> PiPStyle {
        var s = PiPStyle()
        s.widthRatio = width
        s.margin = 0.03
        s.position = .bottomTrailing
        s.freeOrigin = NormalizedPoint(x: x, y: y)
        return s
    }

    func rect(_ s: PiPStyle) -> CGRect {
        CompositionBuilder.pipRect(naturalSize: source, renderSize: renderSize, style: s)
    }

    // ─────────────────────────────────────────────
    print("\n【1】拖右下角：左上角不动")
    // ─────────────────────────────────────────────
    let s1 = makeStyle(0.1, 0.1)
    let r1 = rect(s1)
    check(near(Double(r1.minX), 128, 0.6) && near(Double(r1.minY), 72, 0.6),
          "初始矩形落位", "\(r1)")

    let z1 = PiPGeometry.resize(rect: r1, corner: .bottomTrailing,
                                translation: CGSize(width: 100, height: 100),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s1)
    let n1 = rect(z1)
    check(near(Double(n1.minX), 128, 0.6) && near(Double(n1.minY), 72, 0.6),
          "拖右下角时左上角不动", "\(n1.origin)")
    check(near(Double(n1.width), 509.6, 1.0), "宽度按水平位移增长", "\(n1.width)")
    check(near(Double(n1.width / n1.height), Double(aspect), 0.01),
          "高度跟着宽高比走，不会拉扁", "\(n1.width / n1.height)")

    // ─────────────────────────────────────────────
    print("\n【2】拖左上角：右下角不动")
    // ─────────────────────────────────────────────
    let s2 = makeStyle(0.5, 0.3)
    let r2 = rect(s2)
    let anchorX = Double(r2.maxX), anchorY = Double(r2.maxY)

    let z2 = PiPGeometry.resize(rect: r2, corner: .topLeading,
                                translation: CGSize(width: -100, height: -100),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s2)
    let n2 = rect(z2)
    check(near(Double(n2.maxX), anchorX, 0.6) && near(Double(n2.maxY), anchorY, 0.6),
          "拖左上角时右下角不动", "\(n2.maxX),\(n2.maxY) vs \(anchorX),\(anchorY)")
    check(n2.width > r2.width, "向左上拖是放大", "\(r2.width) → \(n2.width)")

    // ─────────────────────────────────────────────
    print("\n【3】拖右上角 / 左下角")
    // ─────────────────────────────────────────────
    let z3 = PiPGeometry.resize(rect: r2, corner: .topTrailing,
                                translation: CGSize(width: 80, height: -80),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s2)
    let n3 = rect(z3)
    check(near(Double(n3.minX), Double(r2.minX), 0.6), "拖右上角时左边不动", "\(n3.minX)")
    check(near(Double(n3.maxY), Double(r2.maxY), 0.6), "拖右上角时下边不动", "\(n3.maxY)")
    check(n3.width > r2.width, "向右上拖是放大", "\(r2.width) → \(n3.width)")

    let z4 = PiPGeometry.resize(rect: r2, corner: .bottomLeading,
                                translation: CGSize(width: -80, height: 80),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s2)
    let n4 = rect(z4)
    check(near(Double(n4.maxX), Double(r2.maxX), 0.6), "拖左下角时右边不动", "\(n4.maxX)")
    check(near(Double(n4.minY), Double(r2.minY), 0.6), "拖左下角时上边不动", "\(n4.minY)")

    // ─────────────────────────────────────────────
    print("\n【4】放大到超出画幅：停在留白线上")
    // ─────────────────────────────────────────────
    let z5 = PiPGeometry.resize(rect: r2, corner: .bottomTrailing,
                                translation: CGSize(width: 3000, height: 3000),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s2)
    let n5 = rect(z5)
    let marginPx = 0.03 * Double(renderSize.width)
    check(Double(n5.maxX) <= Double(renderSize.width) - marginPx + 1,
          "不会顶出右留白", "\(n5.maxX)")
    check(Double(n5.maxY) <= Double(renderSize.height) - marginPx + 1,
          "不会顶出下留白", "\(n5.maxY)")
    check(near(Double(n5.minX), Double(r2.minX), 0.6), "放大时左上角仍然不动", "\(n5.minX)")

    // ─────────────────────────────────────────────
    print("\n【5】缩到最小 / 放到最大")
    // ─────────────────────────────────────────────
    let z6 = PiPGeometry.resize(rect: r2, corner: .bottomTrailing,
                                translation: CGSize(width: -3000, height: -3000),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s2)
    check(near(z6.widthRatio, PiPStyle.widthRange.lowerBound, 0.002),
          "缩到最小停在 10%（拖过对角不会反向放大）", "\(z6.widthRatio)")

    let s7 = makeStyle(0.05, 0.05, width: 0.5)
    let r7 = rect(s7)
    let z7 = PiPGeometry.resize(rect: r7, corner: .bottomTrailing,
                                translation: CGSize(width: 3000, height: 3000),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s7)
    check(z7.widthRatio <= PiPStyle.widthRange.upperBound + 0.001,
          "放到最大不超过 75%", "\(z7.widthRatio)")
    check(z7.widthRatio > 0.5, "放大确实生效了", "\(z7.widthRatio)")

    // ─────────────────────────────────────────────
    print("\n【6】九宫格模式拖角：自动转自由位置")
    // ─────────────────────────────────────────────
    var s8 = PiPStyle()
    s8.widthRatio = 0.32
    s8.margin = 0.03
    s8.position = .center          // 放角落时锚点外侧已经没空间，测不出「变大」
    s8.freeOrigin = nil
    let r8 = rect(s8)
    let z8 = PiPGeometry.resize(rect: r8, corner: .bottomTrailing,
                                translation: CGSize(width: 60, height: 60),
                                renderSize: renderSize, margin: 0.03,
                                aspect: aspect, style: s8)
    check(z8.freeOrigin != nil, "拖角后写入 freeOrigin", "\(String(describing: z8.freeOrigin))")
    let n8 = rect(z8)
    check(near(Double(n8.minX), Double(r8.minX), 0.6), "左上角保持原九宫格位置", "\(n8.minX)")
    check(near(Double(n8.minY), Double(r8.minY), 0.6), "上边也保持不动", "\(n8.minY)")
    check(z8.widthRatio > 0.32, "尺寸变大", "\(z8.widthRatio)")

    // ─────────────────────────────────────────────
    print("\n【7】退化输入不崩")
    // ─────────────────────────────────────────────
    let zero = PiPGeometry.resize(rect: .zero, corner: .bottomTrailing,
                                  translation: CGSize(width: 100, height: 100),
                                  renderSize: renderSize, margin: 0.03,
                                  aspect: aspect, style: s1)
    check(zero == s1, "零矩形原样返回")

    let badAspect = PiPGeometry.resize(rect: r1, corner: .bottomTrailing,
                                       translation: CGSize(width: 100, height: 100),
                                       renderSize: renderSize, margin: 0.03,
                                       aspect: 0, style: s1)
    check(badAspect == s1, "宽高比非法原样返回")

    // ─────────────────────────────────────────────
    print("\n【8】真导出：拖角缩放后画面正确")
    // ─────────────────────────────────────────────
    do {
        let start = makeStyle(0.1, 0.1)
        let startRect = rect(start)
        // 拖右下角 +200px（画幅像素）
        let resized = PiPGeometry.resize(rect: startRect, corner: .bottomTrailing,
                                         translation: CGSize(width: 200, height: 200),
                                         renderSize: renderSize, margin: 0.03,
                                         aspect: aspect, style: start)
        print("  缩放后 widthRatio = \(String(format: "%.3f", resized.widthRatio))")

        let base = item("底", url: baseURL, start: 0, duration: 4)
        let overlay = item("画中画", url: pipURL, start: 0, duration: 4, lane: 1, pip: resized)

        let build = try await CompositionBuilder.build(items: [base, overlay],
                                                       renderSize: renderSize,
                                                       fps: 30)
        let (ok, message) = await export(build, to: "\(dir)/out-resized.mov")
        check(ok, "拖角缩放后能导出", message)

        if ok {
            let out = URL(fileURLWithPath: "\(dir)/out-resized.mov")
            let target = rect(resized)
            let insideX = Double(target.maxX - 20) / Double(renderSize.width)
            let outsideX = Double(target.maxX + 20) / Double(renderSize.width)
            let midY = Double(target.midY) / Double(renderSize.height)

            let inside = await sample(out, at: 1.5, x: insideX, y: midY)
            let outside = await sample(out, at: 1.5, x: outsideX, y: midY)
            check(inside?.isYellow == true, "新边界内仍是画中画", "\(inside?.text ?? "nil") @x=\(insideX)")
            check(outside?.isBlue == true, "新边界外回到主画面", "\(outside?.text ?? "nil") @x=\(outsideX)")
        }
    }

    print("\n─────────────────────────────")
    print("通过 \(passed) / \(passed + failed)")
    if failed > 0 { print("失败 \(failed) 条") }
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
