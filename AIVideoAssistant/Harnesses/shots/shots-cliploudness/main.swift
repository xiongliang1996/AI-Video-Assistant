//
//  片段响度对齐：面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-cliploudness"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

@MainActor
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

// MARK: - 素材：三段音量差很多的「录音」

let seconds = 6.0

func makeVoice(_ name: String, amplitude: Double) -> URL {
    let url = URL(fileURLWithPath: "\(dir)/\(name).caf")
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file = try! AVAudioFile(forWriting: url, settings: format.settings)
    let frames = Int(seconds * 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for c in 0..<2 {
        for i in 0..<frames {
            let t = Double(i) / 48000
            let envelope = 0.55 + 0.45 * sin(2 * .pi * 0.7 * t)
            var value = amplitude * envelope * sin(2 * .pi * 190 * t)
            value += amplitude * 0.36 * sin(2 * .pi * 380 * t)
            buffer.floatChannelData![c][i] = Float(value)
        }
    }
    try! file.write(from: buffer)
    return url
}

// A 故意录得很顶：对齐到最响时它增益是 0，但峰值本身已经超过 −1 dBFS
let loudURL = makeVoice("voice-loud", amplitude: 0.95)
let midURL = makeVoice("voice-mid", amplitude: 0.21)
let quietURL = makeVoice("voice-quiet", amplitude: 0.026)

// MARK: - 视频素材：一个带声音的、一个没音轨的

let plateSize = CGSize(width: 320, height: 180)

/// 无声画面
func makePlate(_ name: String) -> URL {
    let url = URL(fileURLWithPath: "\(dir)/\(name).mov")
    try? FileManager.default.removeItem(at: url)
    let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: plateSize.width,
        AVVideoHeightKey: plateSize.height
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: [
                                                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                        kCVPixelBufferWidthKey as String: plateSize.width,
                                                        kCVPixelBufferHeightKey as String: plateSize.height
                                                       ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let total = Int(seconds * 15)
    for frame in 0..<total {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let pixelBuffer = buffer else { continue }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer)!,
                                width: Int(plateSize.width), height: Int(plateSize.height),
                                bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(red: 0.18, green: 0.42, blue: 0.72, alpha: 1))
        context.fill(CGRect(origin: .zero, size: plateSize))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    while sem.wait(timeout: .now()) == .timedOut {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return url
}

/// 把画面和一段音轨合成「手机拍的原片」
func mux(plate: URL, audio: URL, to out: URL) -> URL? {
    try? FileManager.default.removeItem(at: out)
    let comp = AVMutableComposition()
    let vAsset = AVURLAsset(url: plate)
    let aAsset = AVURLAsset(url: audio)
    guard let vTrack = vAsset.tracks(withMediaType: .video).first,
          let aTrack = aAsset.tracks(withMediaType: .audio).first,
          let cv = comp.addMutableTrack(withMediaType: .video,
                                        preferredTrackID: kCMPersistentTrackID_Invalid),
          let ca = comp.addMutableTrack(withMediaType: .audio,
                                        preferredTrackID: kCMPersistentTrackID_Invalid)
    else { return nil }
    let range = CMTimeRange(start: .zero, duration: vAsset.duration)
    do {
        try cv.insertTimeRange(range, of: vTrack, at: .zero)
        try ca.insertTimeRange(CMTimeRange(start: .zero,
                                           duration: CMTimeMinimum(vAsset.duration, aAsset.duration)),
                               of: aTrack, at: .zero)
    } catch {
        return nil
    }
    guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality)
    else { return nil }
    session.outputURL = out
    session.outputFileType = .mov
    let sem = DispatchSemaphore(value: 0)
    session.exportAsynchronously { sem.signal() }
    while sem.wait(timeout: .now()) == .timedOut {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return session.status == .completed ? out : nil
}

let plateURL = makePlate("plate")
let silentURL = makePlate("plate-silent")
let talkingURL = mux(plate: plateURL, audio: midURL,
                     to: URL(fileURLWithPath: "\(dir)/talking.mov"))
print("视频素材：带声音 \(talkingURL != nil ? "ok" : "失败") · 无声 \(silentURL.path)")

var finished = false
let liveURL = URL(fileURLWithPath: "\(dir)/live-presets.json")
try? FileManager.default.removeItem(at: liveURL)
ExportPresetStore.overrideURL = liveURL

Task { @MainActor in
    let state = AppState.shared

    var a = TimelineItem(type: .audio, name: "口播 A · 相机收音", startTime: 0, duration: seconds,
                         assetURL: loudURL)
    a.trackLane = 1
    a.properties.fadeIn = 0; a.properties.fadeOut = 0

    var c = TimelineItem(type: .audio, name: "口播 C · 领夹麦", startTime: seconds * 2, duration: seconds,
                         assetURL: quietURL)
    c.trackLane = 1
    c.properties.fadeIn = 0; c.properties.fadeOut = 0
    // 这段带一条包络：对齐时整组关键帧一起缩放
    c.properties.setKeyframes([
        Keyframe(time: 0.0, value: 1.0),
        Keyframe(time: 3.0, value: 0.55),
        Keyframe(time: 6.0, value: 1.0)
    ], for: .volume)

    // 手机拍的原片：声音在视频里，和对齐面板里的音频片段走同一套处理
    var talking = TimelineItem(type: .video, name: "口播 B · 手机原片",
                               startTime: seconds, duration: seconds, assetURL: talkingURL)
    talking.properties.fadeIn = 0; talking.properties.fadeOut = 0

    // 没音轨的画面：留在列表里标「静音」，不会被悄悄抹掉
    let silent = TimelineItem(type: .video, name: "空镜 D · 无音轨",
                              startTime: seconds * 3, duration: seconds, assetURL: silentURL)

    var project = state.currentProject
    project.settings = ExportSettings(resolution: .r720p)
    state.currentProject = project
    state.timeline = [a, talking, c, silent]
    state.selectAll()
    state.beginClipLoudnessAlign()
}

// 测量是异步的，让主线程空出来等它跑完
var rounds = 0
var measuring = true
while measuring && rounds < 600 {
    try? await Task.sleep(nanoseconds: 20_000_000)
    measuring = await MainActor.run { AppState.shared.measuringClipLoudness }
    rounds += 1
}
print("测量用了 \(rounds) 轮")

await MainActor.run {
    let state = AppState.shared
    print("方案条数：\(state.clipLoudnessPlan.count)")
    for row in state.clipLoudnessPlan {
        print(String(format: "    %@ %@ %.1f LUFS · 峰值 %.1f → %.1f dBFS · %+.1f dB · 音量 %.0f%%%@",
                     row.isVideo ? "[视频]" : "[音频]", row.name, row.integrated,
                     row.peakDBFS, row.predictedPeakDBFS,
                     row.gainDB, row.newVolume * 100,
                     row.isSilent ? " · 静音" : (row.exceedsPeak ? " · 会削波" : "")))
    }

    // ① 对齐到最响的片段：最轻的那条会顶到 200% 上限
    state.showingClipLoudness = true
    render(ClipLoudnessView().environmentObject(state),
           size: NSSize(width: 500, height: 396),
           path: "\(dir)/panel-loudest.png", title: "响度对齐 · 对齐到最响")

    // ② 切到 −14 LUFS：全部往下压
    state.updateClipLoudnessTarget(.fixed(-14))
    render(ClipLoudnessView().environmentObject(state),
           size: NSSize(width: 500, height: 396),
           path: "\(dir)/panel-fixed14.png", title: "响度对齐 · 固定 −14 LUFS")

    // ③ 时间线上那个新按钮
    state.showingClipLoudness = false
    state.timelineZoom = 0.8
    render(TimelineView().environmentObject(state),
           size: NSSize(width: 1120, height: 240),
           path: "\(dir)/timeline-toolbar.png", title: "时间线 · 响度对齐按钮")

    try? FileManager.default.removeItem(at: liveURL)
    exit(0)
}
