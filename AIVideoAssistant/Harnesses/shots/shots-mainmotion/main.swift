//
//  主画面入场动效：两行序列图 + 属性面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-mainmotion"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let work = "\(dir)/work"
try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)

func render(_ rootView: some View, size: NSSize, path: String, title: String, settle: Double = 1.6) {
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

/// 夕阳渐变素材（带一个白太阳），位移和缩放都看得清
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
        let colors = [CGColor(red: 0.12, green: 0.24, blue: 0.62, alpha: 1),
                      CGColor(red: 0.99, green: 0.62, blue: 0.24, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: colors, locations: [0, 1])!
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: 0, y: size.height),
                               end: CGPoint(x: 0, y: 0), options: [])
        ctx.setFillColor(CGColor(red: 1, green: 0.97, blue: 0.88, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: size.width * 0.66, y: size.height * 0.36,
                                   width: size.width * 0.13, height: size.width * 0.13))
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

let sunset = try makeSunset(path: "\(work)/sunset.mov",
                            size: CGSize(width: 1280, height: 720), seconds: 3)

func mainClip(_ motion: ItemMotion) -> TimelineItem {
    var item = TimelineItem(type: .video, name: "夕阳", startTime: 0, duration: 3, assetURL: sunset)
    item.trackLane = 0
    item.properties.fadeIn = 0
    item.properties.fadeOut = 0
    item.properties.motion = motion
    return item
}

// MARK: - 1. 两行序列

var rows: [[(CGImage, String)]] = []
let plans: [(ItemMotion, [(Double, String)])] = [
    (ItemMotion(enterMotion: .fromLeft, enterDuration: 0.9),
     [(0.03, "0.03s"), (0.18, "0.18s"), (0.38, "0.38s"), (0.62, "0.62s"), (1.20, "1.20s")]),
    (ItemMotion(enterMotion: .zoom, enterDuration: 0.9),
     [(0.03, "0.03s"), (0.18, "0.18s"), (0.38, "0.38s"), (0.62, "0.62s"), (1.20, "1.20s")])
]

for (index, plan) in plans.enumerated() {
    guard let build = try? await CompositionBuilder.build(items: [mainClip(plan.0)],
                                                          renderSize: CGSize(width: 1280, height: 720),
                                                          fps: 30) else {
        print("构建失败")
        exit(1)
    }
    let path = "\(work)/row\(index).mov"
    guard await export(build, to: path) else {
        print("导出失败 row\(index)")
        exit(1)
    }
    var cells: [(CGImage, String)] = []
    for (t, label) in plan.1 {
        if let cg = await grab(path, at: t) { cells.append((cg, label)) }
    }
    rows.append(cells)
}

guard rows.count == 2, rows[0].count == 5, rows[1].count == 5 else {
    print("取帧失败 \(rows.map(\.count))")
    exit(1)
}

let cellW: CGFloat = 300
let cellH: CGFloat = 169
let gap: CGFloat = 12
let labelH: CGFloat = 26
let rowTitleW: CGFloat = 148
let pad: CGFloat = 22
let totalW = pad * 2 + rowTitleW + cellW * 5 + gap * 4
let totalH = pad * 2 + (cellH + labelH) * 2 + 18

let space = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(totalW), height: Int(totalH),
                    bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

let titles = ["主画面 · 滑入 0.9s", "主画面 · 放大 0.9s"]

for (rowIndex, cells) in rows.enumerated() {
    let rowBottom = totalH - pad - CGFloat(rowIndex + 1) * (cellH + labelH)
        - CGFloat(rowIndex) * 18
    for (index, cell) in cells.enumerated() {
        let x = pad + rowTitleW + CGFloat(index) * (cellW + gap)
        let rect = CGRect(x: x, y: rowBottom + labelH, width: cellW, height: cellH)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.clip()
        ctx.draw(cell.0, in: rect)
        ctx.restoreGState()

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(calibratedRed: 0.35, green: 0.36, blue: 0.42, alpha: 1),
            .paragraphStyle: style
        ]
        let text = NSAttributedString(string: cell.1, attributes: attrs)
        let line = CTLineCreateWithAttributedString(text)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        ctx.textPosition = CGPoint(x: x + (cellW - bounds.width) / 2, y: rowBottom + 7)
        CTLineDraw(line, ctx)
    }

    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.2, alpha: 1)
    ]
    let text = NSAttributedString(string: titles[rowIndex], attributes: attrs)
    let line = CTLineCreateWithAttributedString(text)
    ctx.textPosition = CGPoint(x: pad + 4, y: rowBottom + labelH + cellH / 2 - 6)
    CTLineDraw(line, ctx)
}

if let png = ctx.makeImage(),
   let data = NSBitmapImageRep(cgImage: png).representation(using: .png, properties: [:]) {
    try? data.write(to: URL(fileURLWithPath: "\(dir)/sequence.png"))
    print("📸 \(dir)/sequence.png \(Int(totalW))x\(Int(totalH))")
}

// MARK: - 2. 属性面板（主画面片段）

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    var item = mainClip(ItemMotion(enterMotion: .fromLeft, enterDuration: 0.8,
                                   exitMotion: .fade, exitDuration: 0.5))
    item.properties.fadeIn = 0.4
    item.properties.fadeOut = 0.4

    let state = AppState.shared
    state.timeline = [item]
    state.selectedItemIDs = [item.id]

    // 右边留 12pt 空白：离屏 cacheDisplay 会裁掉最右约 11px，
    // 让这点损失落在空白上，而不是数值框的右边框上
    render(HStack(spacing: 0) {
        PropertiesPanel().environmentObject(state)
        Color.clear.frame(width: 12)
    },
           size: NSSize(width: 300, height: 900),
           path: "\(dir)/panel.png", title: "属性 · 主画面动效")
    exit(0)
}
