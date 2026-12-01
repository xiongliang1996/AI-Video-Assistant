//
//  手动框选噪声段：时间线截图 + 设置面板 + 噪声谱对比
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-noisepick"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

func render(_ rootView: some View, size: NSSize, path: String, title: String, settle: Double = 1.8) {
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

// MARK: - 素材

let seconds = 8.0
let audioURL = URL(fileURLWithPath: "\(dir)/voice.caf")
let videoURL = URL(fileURLWithPath: "\(dir)/plate.mov")

do {
    try? FileManager.default.removeItem(at: audioURL)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
    let frames = Int(seconds * 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for c in 0..<2 {
        var state: UInt64 = 20261128 &+ UInt64(c &* 7919)
        for i in 0..<frames {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u = Double((state >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
            var value = (u * 2 - 1) * 0.022
            let t = Double(i) / 48000
            value += 0.006 * sin(2 * .pi * 50 * t)
            let phase = t.truncatingRemainder(dividingBy: 3.0)
            if phase < 1.8 {
                let local = phase / 1.8
                let envelope = 0.25 + 0.75 * sin(.pi * min(1, local * 1.1))
                let syllable = 0.55 + 0.45 * abs(sin(t * 5.1))
                let carrier = sin(2 * .pi * 196 * t) * 0.6
                    + sin(2 * .pi * 392 * t) * 0.3
                    + sin(2 * .pi * 784 * t) * 0.1
                value += 0.13 * envelope * syllable * carrier
            }
            buffer.floatChannelData![c][i] = Float(value)
        }
    }
    try file.write(from: buffer)

    // 纯色画面，够缩略图用
    try? FileManager.default.removeItem(at: videoURL)
    let size = CGSize(width: 640, height: 360)
    let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: size.width,
        AVVideoHeightKey: size.height
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: [
                                                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                        kCVPixelBufferWidthKey as String: size.width,
                                                        kCVPixelBufferHeightKey as String: size.height
                                                       ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<Int(seconds * 30) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let pixelBuffer = buffer else { continue }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let context = CGContext(data: base, width: Int(size.width), height: Int(size.height),
                                bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        let hue = Double(frame) / Double(Int(seconds * 30))
        context.setFillColor(CGColor(red: 0.20 + 0.10 * hue, green: 0.40, blue: 0.62 - 0.12 * hue, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    while sem.wait(timeout: .now()) == .timedOut {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    print("素材就绪")
}

var videoItem = TimelineItem(type: .video, name: "主画面", startTime: 0, duration: seconds, assetURL: videoURL)
videoItem.properties.volume = 0
let voiceItem = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: seconds, assetURL: audioURL)
var subtitle = TimelineItem(type: .subtitle, name: "字幕", startTime: 0.4, duration: 2.6)
subtitle.name = "字幕 · 这一句要留住尾音"
let timeline = [videoItem, voiceItem, subtitle]

// MARK: - 时间线截图

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let state = AppState.shared
    state.timeline = timeline
    state.selectedItemIDs = [voiceItem.id]
    state.updateExportSettings { $0.denoise = .medium }

    // 1) 框选进行中：拖出了一段 1.2–2.6 秒
    state.noisePickMode = true
    state.noiseDraft = NoiseSample(start: 1.2, end: 2.6)
    render(TimelineView().environmentObject(state),
           size: NSSize(width: 1120, height: 300),
           path: "\(dir)/timeline-pick.png", title: "时间线 · 框选噪声段")

    // 2) 已经记下来了
    state.noisePickMode = false
    state.noiseDraft = nil
    state.updateExportSettings { $0.noiseSample = NoiseSample(start: 1.2, end: 2.6) }
    render(TimelineView().environmentObject(state),
           size: NSSize(width: 1120, height: 300),
           path: "\(dir)/timeline-saved.png", title: "时间线 · 已记录噪声段")

    // 3) 设置面板
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 745), path: "\(dir)/panel.png", title: "设置 · 导出")

    exit(0)
}
