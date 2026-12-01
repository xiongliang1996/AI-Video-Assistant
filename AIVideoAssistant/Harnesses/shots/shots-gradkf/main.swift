//
//  调色关键帧：三栏对比图 + 属性面板真机截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics

let dir = "/tmp/aiva-pip/shots-gradkf"
let work = "\(dir)/work"
try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)

func makeSolidVideo(path: String, size: CGSize, seconds: Double,
                    rgb: (Double, Double, Double), fps: Int = 30) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)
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
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixel),
                            width: Int(size.width), height: Int(size.height),
                            bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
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

func item(_ name: String, url: URL, start: Double, duration: Double,
          lane: Int = 0) -> TimelineItem {
    var clip = TimelineItem(type: .video, name: name, startTime: start,
                            duration: duration, assetURL: url)
    clip.trackLane = lane
    clip.properties.fadeIn = 0
    clip.properties.fadeOut = 0
    return clip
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
    await session.export()
    return session.status == .completed
}

func grab(_ path: String, at seconds: Double) async -> CGImage? {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    return try? await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
}

// MARK: - 对比素材

let baseURL = try makeSolidVideo(path: "\(work)/base.mov",
                                 size: CGSize(width: 1280, height: 720),
                                 seconds: 3, rgb: (0.55, 0.5, 0.46))

var clip = item("日落海边", url: baseURL, start: 0, duration: 3)
clip.properties.setKeyframes([Keyframe(time: 0, value: -1.3, easing: .easeInOut),
                              Keyframe(time: 3, value: 1.2, easing: .linear)],
                             for: .exposure)
clip.properties.setKeyframes([Keyframe(time: 0, value: -0.9, easing: .easeInOut),
                              Keyframe(time: 3, value: 0.9, easing: .linear)],
                             for: .temperature)
clip.properties.setKeyframes([Keyframe(time: 0, value: 0.55, easing: .easeInOut),
                              Keyframe(time: 3, value: 1.35, easing: .linear)],
                             for: .saturation)

let build = try await CompositionBuilder.build(items: [clip],
                                              renderSize: CGSize(width: 1280, height: 720),
                                              fps: 30)
let outPath = "\(work)/graded.mov"
guard await export(build, to: outPath) else {
    print("导出失败")
    exit(1)
}

let shots: [(Double, String)] = [(0.15, "0.15s · 冷 / 暗 / 灰"),
                                 (1.5, "1.5s · 中性"),
                                 (2.85, "2.85s · 暖 / 亮 / 艳")]
var frames: [(CGImage, String)] = []
for (t, title) in shots {
    if let cg = await grab(outPath, at: t) {
        frames.append((cg, title))
    }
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

// MARK: - 属性面板（真机窗口截屏，避免离屏渲染的右侧裁切伪影）

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    var panelItem = item("日落海边", url: baseURL, start: 0, duration: 3)
    panelItem.properties.setKeyframes([Keyframe(time: 0, value: -1.3, easing: .easeInOut),
                                       Keyframe(time: 1.5, value: 0.2),
                                       Keyframe(time: 3, value: 1.2)],
                                      for: .exposure)
    panelItem.properties.setKeyframes([Keyframe(time: 0, value: -0.9),
                                       Keyframe(time: 3, value: 0.9)],
                                      for: .temperature)

    let state = AppState.shared
    state.timeline = [panelItem]
    state.selectedItemIDs = [panelItem.id]
    state.currentTime = 1.5

    let window = NSWindow(contentRect: NSRect(x: 160, y: 60, width: 288, height: 1400),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "属性 · 调色关键帧"
    window.contentView = NSHostingView(rootView: PropertiesPanel().environmentObject(state))
    window.makeKeyAndOrderFront(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(2.0))
    if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "\(dir)/panel-full.png"))
            print("📸 panel-full \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
    window.close()
    exit(0)
}
