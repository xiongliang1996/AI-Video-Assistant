//
//  九种转场的展示图：四种新方向各 4 帧
//

import Foundation
import AVFoundation
import AppKit
import SwiftUI
import CoreText
import CoreGraphics

let work = "/tmp/aiva-pip/shots-transition/work"
try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
let dir = "/tmp/aiva-pip/shots-transition"

let renderSize = CGSize(width: 1280, height: 720)

/// 纯色底 + 一个白方块。方块在角上，这样推入的方向和缩放的位移都看得出来
func makeCard(path: String, base: (Double, Double, Double), markTop: Bool,
              seconds: Double) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(renderSize.width),
        AVVideoHeightKey: Int(renderSize.height)
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(renderSize.width),
            kCVPixelBufferHeightKey as String: Int(renderSize.height)
        ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<Int(seconds * 30) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let pixel = buffer else { continue }
        CVPixelBufferLockBaseAddress(pixel, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel),
                                width: Int(renderSize.width), height: Int(renderSize.height),
                                bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(red: base.0, green: base.1, blue: base.2, alpha: 1))
        context.fill(CGRect(origin: .zero, size: renderSize))
        // CGContext 原点在左下
        let size = renderSize.width * 0.13
        let rect = markTop
            ? CGRect(x: renderSize.width * 0.06, y: renderSize.height - size - renderSize.width * 0.06,
                     width: size, height: size)
            : CGRect(x: renderSize.width - size - renderSize.width * 0.06, y: renderSize.width * 0.06,
                     width: size, height: size)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
        context.fill(rect)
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

let warmURL = try makeCard(path: "\(work)/warm.mov", base: (0.78, 0.24, 0.22),
                           markTop: true, seconds: 4)
let coolURL = try makeCard(path: "\(work)/cool.mov", base: (0.20, 0.32, 0.72),
                           markTop: false, seconds: 4)

func pair(_ transition: TransitionType) -> [TimelineItem] {
    var a = TimelineItem(type: .video, name: "A", startTime: 0, duration: 2, assetURL: warmURL)
    a.trackLane = 0
    a.properties.fadeIn = 0
    a.properties.fadeOut = 0
    var b = TimelineItem(type: .video, name: "B", startTime: 2, duration: 2, assetURL: coolURL)
    b.trackLane = 0
    b.properties.fadeIn = 0
    b.properties.fadeOut = 0
    b.transition = transition
    b.transitionDuration = 0.6
    return [a, b]
}

// MARK: - 取帧

let rows: [(String, [TransitionType])] = [
    ("右滑推入", [.slideRight]),
    ("上滑推入", [.slideUp]),
    ("下滑推入", [.slideDown]),
    ("缩放拉出", [.zoomOut])
]
let progress: [(Double, String)] = [(0.10, "10%"), (0.40, "40%"), (0.70, "70%"), (0.95, "95%")]

var images: [[(CGImage, String)]] = []

for (_, types) in rows {
    guard let build = try? await CompositionBuilder.build(items: pair(types[0]),
                                                          renderSize: renderSize, fps: 30) else {
        print("构建失败"); exit(1)
    }
    let path = "\(work)/\(types[0].rawValue).mov"
    guard await export(build, to: path) else {
        print("导出失败 \(types[0].rawValue)"); exit(1)
    }
    var cells: [(CGImage, String)] = []
    for (p, label) in progress {
        if let cg = await grab(path, at: 2.0 + 0.6 * p) { cells.append((cg, label)) }
    }
    images.append(cells)
}

guard images.allSatisfy({ $0.count == 4 }) else {
    print("取帧失败 \(images.map(\.count))"); exit(1)
}

// MARK: - 拼图

let cellW: CGFloat = 300
let cellH: CGFloat = 169
let gap: CGFloat = 12
let labelH: CGFloat = 26
let rowTitleW: CGFloat = 132
let pad: CGFloat = 22
let totalW = pad * 2 + rowTitleW + cellW * 4 + gap * 3
let totalH = pad * 2 + (cellH + labelH) * 4 + 16 * 3

let ctx = CGContext(data: nil, width: Int(totalW), height: Int(totalH),
                    bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

for (rowIndex, cells) in images.enumerated() {
    let rowBottom = totalH - pad - CGFloat(rowIndex + 1) * (cellH + labelH)
        - CGFloat(rowIndex) * 16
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
    let text = NSAttributedString(string: rows[rowIndex].0, attributes: attrs)
    let line = CTLineCreateWithAttributedString(text)
    ctx.textPosition = CGPoint(x: pad + 4, y: rowBottom + labelH + cellH / 2 - 6)
    CTLineDraw(line, ctx)
}

if let png = ctx.makeImage(),
   let data = NSBitmapImageRep(cgImage: png).representation(using: .png, properties: [:]) {
    try? data.write(to: URL(fileURLWithPath: "\(dir)/transitions.png"))
    print("📸 \(dir)/transitions.png \(Int(totalW))x\(Int(totalH))")
}

// MARK: - 属性面板（转场菜单分组看不出来，截面板本身）

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    var items = pair(.slideUp)
    items[1].properties.fadeIn = 0
    items[1].properties.fadeOut = 0

    let state = AppState.shared
    state.timeline = items
    state.selectedItemIDs = [items[1].id]

    func render<V: View>(_ view: V, size: NSSize, path: String) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 60, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("📸 \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }

    render(HStack(spacing: 0) {
        PropertiesPanel().environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 300, height: 700), path: "\(dir)/panel.png")
    exit(0)
}
