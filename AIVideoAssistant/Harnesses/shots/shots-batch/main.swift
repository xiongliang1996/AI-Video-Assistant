//
//  多选批量调色 / 外观：效果对比 + 面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-batch"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let work = "\(dir)/work"
try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)

func render(_ rootView: some View, size: NSSize, path: String, title: String, settle: Double = 1.2) {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 60, width: size.width, height: size.height),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = title
    window.contentView = NSHostingView(rootView: rootView)
    window.makeKeyAndOrderFront(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(settle))
    if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            print("📸 \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
    window.close()
}

/// 夕阳渐变：上半蓝、下半橙。冷暖变化在这种素材上一眼看得出来
func makeSunset(path: String, size: CGSize, seconds: Double) throws -> URL {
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
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixel),
                            width: Int(size.width), height: Int(size.height),
                            bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)!
        let colors = [CGColor(red: 0.16, green: 0.30, blue: 0.72, alpha: 1),
                      CGColor(red: 0.98, green: 0.56, blue: 0.22, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: colors, locations: [0, 1])!
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: 0, y: size.height),
                               end: CGPoint(x: 0, y: 0),
                               options: [])
        // 一个白色圆当「太阳」，方便看出对比度
        ctx.setFillColor(CGColor(red: 1, green: 0.96, blue: 0.86, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: size.width * 0.62, y: size.height * 0.34,
                                   width: size.width * 0.16, height: size.width * 0.16))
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

func grab(_ path: String, at seconds: Double) async -> CGImage? {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    return try? await gen.image(at: CompositionBuilder.cmt(seconds)).image
}

func export(_ build: CompositionBuild, to path: String) async -> Bool {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    guard let session = AVAssetExportSession(asset: build.composition,
                                             presetName: AVAssetExportPresetHighestQuality) else {
        return false
    }
    session.outputURL = url
    session.outputFileType = .mov
    session.videoComposition = build.videoComposition
    session.audioMix = build.audioMix
    await session.export()
    return session.status == .completed
}

// MARK: - 1. 三栏对比：批量暖调只影响选中的两条

let sunset = try makeSunset(path: "\(work)/sunset.mov",
                            size: CGSize(width: 1280, height: 720), seconds: 3)

func solid(_ start: Double) -> TimelineItem {
    var c = TimelineItem(type: .video, name: "夕阳", startTime: start,
                         duration: 1.0, assetURL: sunset)
    c.trackLane = 0
    c.properties.fadeIn = 0
    c.properties.fadeOut = 0
    return c
}

let c0 = solid(0)
let c1 = solid(1)
let c2 = solid(2)
let warmPreset = ColorGrade.presets[1]
let applied = BatchEdit.applyGrade(to: [c0, c1, c2], ids: [c0.id, c2.id]) { $0 = warmPreset.grade }

let build = try await CompositionBuilder.build(items: applied.items,
                                              renderSize: CGSize(width: 1280, height: 720),
                                              fps: 30)
let outPath = "\(work)/batch.mov"
guard await export(build, to: outPath) else {
    print("导出失败")
    exit(1)
}

let shots: [(Double, String)] = [(0.5, "0.5s · 批量暖调（选中）"),
                                 (1.5, "1.5s · 原样（未选中）"),
                                 (2.5, "2.5s · 批量暖调（选中）")]
var frames: [(CGImage, String)] = []
for (t, title) in shots {
    if let cg = await grab(outPath, at: t) { frames.append((cg, title)) }
}
guard frames.count == 3 else {
    print("取帧失败：\(frames.count)")
    exit(1)
}

let cellW: CGFloat = 480
let cellH: CGFloat = 270
let gap: CGFloat = 16
let labelH: CGFloat = 44
let pad: CGFloat = 24
let totalW = pad * 2 + cellW * 3 + gap * 2
let totalH = pad * 2 + cellH + labelH

let space = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(totalW), height: Int(totalH),
                    bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

for (index, entry) in frames.enumerated() {
    let x = pad + CGFloat(index) * (cellW + gap)
    let y = pad + labelH
    let rect = CGRect(x: x, y: y, width: cellW, height: cellH)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.clip()
    ctx.draw(entry.0, in: rect)
    ctx.restoreGState()
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.setStrokeColor(CGColor(red: 0.82, green: 0.82, blue: 0.85, alpha: 1))
    ctx.setLineWidth(1)
    ctx.strokePath()

    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.2, alpha: 1),
        .paragraphStyle: style
    ]
    let text = NSAttributedString(string: entry.1, attributes: attributes)
    let line = CTLineCreateWithAttributedString(text)
    let bounds = CTLineGetBoundsWithOptions(line, [])
    ctx.textPosition = CGPoint(x: x + (cellW - bounds.width) / 2, y: pad + 14)
    CTLineDraw(line, ctx)
}

if let png = ctx.makeImage(),
   let data = NSBitmapImageRep(cgImage: png).representation(using: .png, properties: [:]) {
    try? data.write(to: URL(fileURLWithPath: "\(dir)/compare.png"))
    print("📸 \(dir)/compare.png \(Int(totalW))x\(Int(totalH))")
}

// MARK: - 2. 面板：多选（两条画面调色不一致 + 两个画中画圆角不一致）

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    var m1 = TimelineItem(type: .video, name: "海面", startTime: 0, duration: 2, assetURL: sunset)
    m1.trackLane = 0
    m1.properties.grade = ColorGrade(exposure: 0.3, contrast: 1.1, saturation: 1.2, temperature: 0.4)

    var m2 = TimelineItem(type: .video, name: "沙滩", startTime: 2, duration: 2, assetURL: sunset)
    m2.trackLane = 0
    m2.properties.grade = ColorGrade(exposure: -0.4, contrast: 0.95, saturation: 0.9, temperature: -0.3)

    var p1 = TimelineItem(type: .video, name: "画中画 A", startTime: 0, duration: 2, assetURL: sunset)
    p1.trackLane = 1
    p1.properties.pip.cornerRadius = 0.16
    p1.properties.pip.borderWidth = 0.02
    p1.properties.pip.shadowRadius = 0.06

    var p2 = TimelineItem(type: .video, name: "画中画 B", startTime: 2, duration: 2, assetURL: sunset)
    p2.trackLane = 1
    p2.properties.pip.cornerRadius = 0.5
    p2.properties.pip.shadowRadius = 0.14

    let state = AppState.shared
    state.timeline = [m1, m2, p1, p2]
    state.selectedItemIDs = [m1.id, m2.id, p1.id, p2.id]

    render(PropertiesPanel().environmentObject(state),
           size: NSSize(width: 300, height: 790),
           path: "\(dir)/panel.png", title: "属性 · 多选批量")
    exit(0)
}
