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

let loudURL = makeVoice("voice-loud", amplitude: 0.42)
let midURL = makeVoice("voice-mid", amplitude: 0.21)
let quietURL = makeVoice("voice-quiet", amplitude: 0.026)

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

    var b = TimelineItem(type: .audio, name: "口播 B · 手机补录", startTime: seconds, duration: seconds,
                         assetURL: midURL)
    b.trackLane = 1
    b.properties.fadeIn = 0; b.properties.fadeOut = 0
    // 这段带一条包络：对齐时整组关键帧一起缩放
    b.properties.setKeyframes([
        Keyframe(time: 0.0, value: 1.0),
        Keyframe(time: 3.0, value: 0.55),
        Keyframe(time: 6.0, value: 1.0)
    ], for: .volume)

    var c = TimelineItem(type: .audio, name: "口播 C · 领夹麦", startTime: seconds * 2, duration: seconds,
                         assetURL: quietURL)
    c.trackLane = 1
    c.properties.fadeIn = 0; c.properties.fadeOut = 0

    var project = state.currentProject
    project.settings = ExportSettings(resolution: .r720p)
    state.currentProject = project
    state.timeline = [a, b, c]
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
        print(String(format: "    %@ %.1f LUFS → %+.1f dB · 音量 %.0f%% · 缺 %.1f dB",
                     row.name, row.integrated, row.gainDB, row.newVolume * 100, row.lostDB))
    }

    // ① 对齐到最响的片段：最轻的那条会顶到 200% 上限
    state.showingClipLoudness = true
    render(ClipLoudnessView().environmentObject(state),
           size: NSSize(width: 470, height: 380),
           path: "\(dir)/panel-loudest.png", title: "响度对齐 · 对齐到最响")

    // ② 切到 −14 LUFS：全部往下压
    state.updateClipLoudnessTarget(.fixed(-14))
    render(ClipLoudnessView().environmentObject(state),
           size: NSSize(width: 470, height: 380),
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
