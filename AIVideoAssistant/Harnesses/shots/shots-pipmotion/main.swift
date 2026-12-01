//
//  画中画入场 / 出场：两行动效序列图 + 属性面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-pipmotion"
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

func makeSolidVideo(path: String, size: CGSize, seconds: Double,
                    rgb: (Double, Double, Double),
                    useGradient: Bool = false) throws -> URL {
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
        if useGradient {
            let colors = [CGColor(red: 0.10, green: 0.13, blue: 0.22, alpha: 1),
                          CGColor(red: 0.30, green: 0.22, blue: 0.42, alpha: 1)] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors, locations: [0, 1])!
            ctx.drawLinearGradient(gradient,
                                   start: CGPoint(x: 0, y: size.height),
                                   end: CGPoint(x: 0, y: 0), options: [])
        } else {
            ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
        }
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

// MARK: - 素材

let bg = try makeSolidVideo(path: "\(work)/bg.mov",
                            size: CGSize(width: 1280, height: 720),
                            seconds: 3, rgb: (0.12, 0.14, 0.24), useGradient: true)
let pip = try makeSolidVideo(path: "\(work)/pip.mov",
                             size: CGSize(width: 640, height: 360),
                             seconds: 3, rgb: (0.98, 0.62, 0.24))

/// 一条时间线：深底 + 暖色画中画（圆角 + 投影，看起来像张卡片）
func build(_ style: PiPStyle) async -> CompositionBuild? {
    var main = TimelineItem(type: .video, name: "背景", startTime: 0, duration: 3, assetURL: bg)
    main.trackLane = 0
    main.properties.fadeIn = 0
    main.properties.fadeOut = 0

    var overlay = TimelineItem(type: .video, name: "画中画", startTime: 0, duration: 3, assetURL: pip)
    overlay.trackLane = 1
    overlay.properties.fadeIn = 0
    overlay.properties.fadeOut = 0
    overlay.properties.pip = style
    overlay.properties.pip.position = .center
    overlay.properties.pip.widthRatio = 0.42
    return try? await CompositionBuilder.build(items: [main, overlay],
                                              renderSize: CGSize(width: 1280, height: 720),
                                              fps: 30)
}

func cardStyle(enter: PiPMotionStyle, enterDuration: Double,
               exit: PiPMotionStyle, exitDuration: Double) -> PiPStyle {
    var style = PiPStyle()
    style.enterMotion = enter
    style.enterDuration = enterDuration
    style.exitMotion = exit
    style.exitDuration = exitDuration
    style.cornerRadius = 0.1
    style.shadowRadius = 0.1
    style.shadowOpacity = 0.55
    return style
}

// MARK: - 1. 两行动效序列

let enterStyle = cardStyle(enter: .fromLeft, enterDuration: 0.9, exit: .none, exitDuration: 0.6)
let exitStyle = cardStyle(enter: .none, enterDuration: 0.6, exit: .zoom, exitDuration: 0.9)

var rows: [[(CGImage, String)]] = []

for (index, style) in [enterStyle, exitStyle].enumerated() {
    guard let build = await build(style) else {
        print("构建失败")
        exit(1)
    }
    let path = "\(work)/row\(index).mov"
    guard await export(build, to: path) else {
        print("导出失败 row\(index)")
        exit(1)
    }
    let times: [(Double, String)] = index == 0
        ? [(0.03, "0.03s"), (0.18, "0.18s"), (0.38, "0.38s"), (0.62, "0.62s"), (1.20, "1.20s")]
        : [(1.60, "1.60s"), (2.20, "2.20s"), (2.55, "2.55s"), (2.78, "2.78s"), (2.97, "2.97s")]
    var cells: [(CGImage, String)] = []
    for (t, label) in times {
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
let rowTitleW: CGFloat = 132
let pad: CGFloat = 22
let totalW = pad * 2 + rowTitleW + cellW * 5 + gap * 4
let totalH = pad * 2 + (cellH + labelH) * 2 + 18

let space = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(totalW), height: Int(totalH),
                    bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

let titles = ["入场 · 左侧滑入 0.9s", "出场 · 缩小淡出 0.9s"]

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

// MARK: - 2. 属性面板

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    var clip = TimelineItem(type: .video, name: "画中画", startTime: 0, duration: 6, assetURL: pip)
    clip.trackLane = 1
    clip.properties.pip.widthRatio = 0.36
    clip.properties.pip.cornerRadius = 0.1
    clip.properties.pip.shadowRadius = 0.1
    clip.properties.pip.enterMotion = .zoom
    clip.properties.pip.enterDuration = 0.7
    clip.properties.pip.exitMotion = .fromLeft
    clip.properties.pip.exitDuration = 0.5

    let state = AppState.shared
    state.timeline = [clip]
    state.selectedItemIDs = [clip.id]

    let window = NSWindow(contentRect: NSRect(x: 200, y: 40, width: 300, height: 640),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "属性 · 动效"
    window.contentView = NSHostingView(rootView: PropertiesPanel().environmentObject(state))
    window.makeKeyAndOrderFront(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(2.0))

    // 滚到「动效」那一块（真机截屏比离屏 cacheDisplay 可靠：
    // 后者会把右侧约 11px 裁掉，贴右边缘的文字看起来像被切了）
    func findScroll(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews {
            if let found = findScroll(sub) { return found }
        }
        return nil
    }
    if let scroll = window.contentView.flatMap(findScroll) {
        let maxY = max(0, scroll.documentView!.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(330, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
        // 截图前把滚动条藏掉：它只是「面板能滚」的提示，会挡住右边的数值框
        RunLoop.main.run(until: Date().addingTimeInterval(2.0))
    }

    // 用离屏 cacheDisplay：`screencapture -l` 这会儿一直报
    // "could not create image from window"（会话层面的问题，重试也没用）。
    // 窗口比面板宽 12pt，让 cacheDisplay 右侧裁掉的那 11px 落在空白上
    guard let view = window.contentView,
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        print("离屏渲染失败")
        exit(1)
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(dir)/panel.png"))
        print("📸 panel \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }
    exit(0)
}
