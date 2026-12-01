//
//  音量包络：时间线截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-envelope"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

func render(_ rootView: some View, size: NSSize, path: String, title: String, settle: Double = 1.8) {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 60, width: size.width, height: size.height),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = title
    window.contentView = NSHostingView(rootView: rootView)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeKey()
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
        for i in 0..<frames {
            let t = Double(i) / 48000
            // 起伏的语音式波形，看起来像一段口播
            let envelope = 0.55 + 0.45 * sin(2 * .pi * 0.7 * t)
            var value = 0.22 * envelope * sin(2 * .pi * 190 * t)
            value += 0.08 * sin(2 * .pi * 380 * t)
            buffer.floatChannelData![c][i] = Float(value)
        }
    }
    try file.write(from: buffer)

    // 视频底板
    try? FileManager.default.removeItem(at: videoURL)
    let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: 320, AVVideoHeightKey: 180
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: [
                                                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                        kCVPixelBufferWidthKey as String: 320,
                                                        kCVPixelBufferHeightKey as String: 180
                                                       ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<Int(seconds * 30) {
        var buffer2: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer2)
        guard let pb = buffer2 else { continue }
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddress(pb)!
        let context = CGContext(data: base, width: 320, height: 180, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(red: 0.16, green: 0.30, blue: 0.46, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        CVPixelBufferUnlockBaseAddress(pb, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    while sem.wait(timeout: .now()) == .timedOut {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
} catch {
    print("素材生成失败：\(error.localizedDescription)")
    exit(1)
}

var finished = false

Task { @MainActor in
    defer { finished = true }

    let liveURL = URL(fileURLWithPath: "\(dir)/live-presets.json")
    try? FileManager.default.removeItem(at: liveURL)
    ExportPresetStore.overrideURL = liveURL

    let state = AppState.shared

    var video = TimelineItem(type: .video, name: "口播画面", startTime: 0, duration: seconds,
                             assetURL: videoURL)
    video.trackLane = 0
    var audio = TimelineItem(type: .audio, name: "口播录音", startTime: 0, duration: seconds,
                             assetURL: audioURL)
    audio.trackLane = 1
    audio.properties.fadeIn = 0
    audio.properties.fadeOut = 0
    // 一条有起伏的包络：前两秒原音量 → 压到 35% → 提回 130% → 收尾
    audio.properties.setKeyframes([
        Keyframe(time: 0.0, value: 1.0),
        Keyframe(time: 2.0, value: 1.0),
        Keyframe(time: 3.0, value: 0.35),
        Keyframe(time: 5.0, value: 0.35),
        Keyframe(time: 6.0, value: 1.3),
        Keyframe(time: 8.0, value: 1.0)
    ], for: .volume)

    var project = state.currentProject
    project.settings = ExportSettings(resolution: .r720p)
    state.currentProject = project
    state.timeline = [video, audio]
    state.select(audio.id, additive: false)
    // 放大一点，让包络的折点看得清
    state.timelineZoom = 1.6

    // ① 编辑模式关闭：淡线
    state.volumeEnvelopeMode = false
    render(TimelineView().environmentObject(state),
           size: NSSize(width: 1120, height: 240),
           path: "\(dir)/timeline-idle.png", title: "时间线 · 包络只读")

    // ② 编辑模式开启：亮线 + 节点
    state.volumeEnvelopeMode = true
    render(TimelineView().environmentObject(state),
           size: NSSize(width: 1120, height: 240),
           path: "\(dir)/timeline-editing.png", title: "时间线 · 包络编辑")

    // ③ 拖拽中的草稿：多一个节点 + 百分比气泡由手势驱动，这里只画草稿态
    state.beginVolumeDraft(itemID: audio.id, time: 1.2, volume: 0.55, grabbing: nil)
    render(TimelineView().environmentObject(state),
           size: NSSize(width: 1120, height: 240),
           path: "\(dir)/timeline-draft.png", title: "时间线 · 拖动中的草稿")
    state.cancelVolumeDraft()

    try? FileManager.default.removeItem(at: liveURL)
    exit(0)
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
