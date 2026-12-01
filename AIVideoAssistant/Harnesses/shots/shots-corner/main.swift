//
//  画中画圆角 / 描边：属性面板截图
//

import SwiftUI
import AppKit
import AVFoundation

let dir = "/tmp/aiva-pip/shots-corner"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

func render(_ rootView: some View, size: NSSize, path: String, title: String, settle: Double = 1.0) {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 80, width: size.width, height: size.height),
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

let work = "/tmp/aiva-pip/shots-corner/work"
try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    func makeSolid(_ path: String, _ rgb: (Double, Double, Double)) -> URL {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.removeItem(at: url)
        let size = CGSize(width: 640, height: 360)
        let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 640, AVVideoHeightKey: 360
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 640,
                kCVPixelBufferHeightKey as String: 360
            ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            guard let pixel = buffer else { continue }
            CVPixelBufferLockBaseAddress(pixel, [])
            let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixel),
                                width: 640, height: 360, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
            ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
            CVPixelBufferUnlockBaseAddress(pixel, [])
            while !input.isReadyForMoreMediaData { usleep(2000) }
            adaptor.append(pixel, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        _ = size
        return url
    }

    let mainURL = makeSolid("\(work)/main.mov", (0.82, 0.12, 0.12))
    let pipURL = makeSolid("\(work)/pip.mov", (0.12, 0.22, 0.88))

    var main = TimelineItem(type: .video, name: "主画面", startTime: 0, duration: 6, assetURL: mainURL)
    main.trackLane = 0
    main.properties.fadeIn = 0
    main.properties.fadeOut = 0

    var overlay = TimelineItem(type: .video, name: "画中画", startTime: 0, duration: 6, assetURL: pipURL)
    overlay.trackLane = 1
    overlay.properties.fadeIn = 0
    overlay.properties.fadeOut = 0
    overlay.properties.pip.widthRatio = 0.34
    overlay.properties.pip.position = .bottomTrailing
    overlay.properties.pip.cornerRadius = 0.16
    overlay.properties.pip.borderWidth = 0.022
    overlay.properties.pip.borderColorHex = 0xFFFFFF

    let state = AppState.shared
    state.timeline = [main, overlay]
    state.selectedItemIDs = [overlay.id]

    render(PropertiesPanel().environmentObject(state),
           size: NSSize(width: 300, height: 900),
           path: "\(dir)/panel-top.png", title: "属性 · 画中画")

    exit(0)
}
