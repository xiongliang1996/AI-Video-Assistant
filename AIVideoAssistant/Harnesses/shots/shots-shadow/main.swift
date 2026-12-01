//
//  画中画投影：对比图 + 属性面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics

let dir = "/tmp/aiva-pip/shots-shadow"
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
          lane: Int = 0, pip: PiPStyle = PiPStyle()) -> TimelineItem {
    var clip = TimelineItem(type: .video, name: name, startTime: start,
                            duration: duration, assetURL: url)
    clip.trackLane = lane
    clip.properties.pip = pip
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

// MARK: - 生成对比素材

let mainURL = try makeSolidVideo(path: "\(work)/main.mov",
                                 size: CGSize(width: 1280, height: 720),
                                 seconds: 2, rgb: (0.85, 0.12, 0.12))
let pipURL = try makeSolidVideo(path: "\(work)/pip.mov",
                                size: CGSize(width: 640, height: 360),
                                seconds: 2, rgb: (0.14, 0.28, 0.92))

struct Shot { let path: String; let title: String }

func makeShot(_ name: String,
              corner: Double,
              shadowRadius: Double,
              shadowOffset: Double = 0.07,
              border: Double = 0) async -> Shot? {
    var style = PiPStyle()
    style.widthRatio = 0.42
    style.position = .center
    style.margin = 0
    style.cornerRadius = corner
    style.borderWidth = border
    style.borderColorHex = 0xFFFFFF
    style.borderOpacity = 1
    style.shadowRadius = shadowRadius
    style.shadowOpacity = 0.8
    style.shadowOffset = shadowOffset
    let items = [item("主画面", url: mainURL, start: 0, duration: 2),
                 item("画中画", url: pipURL, start: 0, duration: 2, lane: 1, pip: style)]
    guard let build = try? await CompositionBuilder.build(items: items,
                                                          renderSize: CGSize(width: 1280, height: 720),
                                                          fps: 30) else { return nil }
    let path = "\(work)/\(name).mov"
    guard await export(build, to: path) else { return nil }
    return Shot(path: path, title: name)
}

let shots: [(String, Shot?)] = [
    ("无投影", await makeShot("a-none", corner: 0.16, shadowRadius: 0)),
    ("轻投影", await makeShot("b-light", corner: 0.16, shadowRadius: 0.06,
                             shadowOffset: 0.05)),
    ("悬浮投影", await makeShot("c-float", corner: 0.16, shadowRadius: 0.14,
                              shadowOffset: 0.07)),
    ("悬浮 + 白色描边", await makeShot("d-border", corner: 0.16, shadowRadius: 0.14,
                                  shadowOffset: 0.07, border: 0.035))
]

var frames: [(CGImage, String)] = []
for (title, shot) in shots {
    guard let shot else { print("导出失败：\(title)"); continue }
    if let cg = await grab(shot.path, at: 0.8) {
        frames.append((cg, title))
    }
}
guard frames.count == 4 else {
    print("取帧失败：\(frames.count)")
    exit(1)
}

// MARK: - 拼图

let cellW: CGFloat = 480
let cellH: CGFloat = 270
let gap: CGFloat = 16
let labelH: CGFloat = 44
let pad: CGFloat = 24
let totalW = pad * 2 + cellW * 4 + gap * 3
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

// MARK: - 属性面板

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    var clip = item("画中画", url: pipURL, start: 0, duration: 6, lane: 1)
    clip.properties.pip.widthRatio = 0.36
    clip.properties.pip.cornerRadius = 0.16
    clip.properties.pip.shadowRadius = 0.14
    clip.properties.pip.shadowOpacity = 0.7
    clip.properties.pip.shadowOffset = 0.07

    let state = AppState.shared
    state.timeline = [clip]
    state.selectedItemIDs = [clip.id]

    render(PropertiesPanel().environmentObject(state),
           size: NSSize(width: 340, height: 1320),
           path: "\(dir)/panel.png", title: "属性 · 投影")

    exit(0)
}
