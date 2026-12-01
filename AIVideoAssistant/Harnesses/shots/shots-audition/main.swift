//
//  音频配方试听：设置面板截图
//
//  结构沿用其它截图 harness：`Task { @MainActor }` 里干活 + 底部 RunLoop 自旋。
//  真跑试听那段用 `await Task.sleep` 轮询——await 会挂起外层任务、让出主 actor，
//  内层 `Task { @MainActor }` 才排得上；同步自旋等不到。
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-audition"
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

// 一段 12 秒的「口播」，够试听用
let voiceURL = URL(fileURLWithPath: "\(dir)/voice.caf")
do {
    try? FileManager.default.removeItem(at: voiceURL)
    let rate = 48000.0
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: voiceURL, settings: fmt.settings)
    let frames = Int(12 * rate)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
    buf.frameLength = AVAudioFrameCount(frames)
    for c in 0..<2 {
        for i in 0..<frames {
            let t = Double(i) / rate
            let env = 0.55 + 0.45 * sin(2 * .pi * 0.7 * t)
            var v = 0.22 * env * sin(2 * .pi * 190 * t)
            v += 0.08 * sin(2 * .pi * 380 * t)
            buf.floatChannelData![c][i] = Float(v)
        }
    }
    try file.write(from: buf)
}

let liveURL = URL(fileURLWithPath: "\(dir)/live-presets.json")
try? FileManager.default.removeItem(at: liveURL)
ExportPresetStore.overrideURL = liveURL

var finished = false

Task { @MainActor in
    let state = AppState.shared

    var audio = TimelineItem(type: .audio, name: "口播录音", startTime: 0, duration: 12, assetURL: voiceURL)
    audio.properties.fadeIn = 0
    audio.properties.fadeOut = 0
    state.timeline = [audio]
    state.currentTime = 2.4

    var settings = ExportSettings(resolution: .r1080p, fps: 30, format: .mp4, quality: .high)
    settings.denoise = .medium
    settings.equalizer = EqualizerSettings(enabled: true, lowCutHz: 80)
    settings.compressor = CompressorSettings(enabled: true, thresholdDB: -20, ratio: 3)
    settings.loudness = .streaming
    var project = state.currentProject
    project.settings = settings
    state.currentProject = project

    // ---- 真跑一遍：点下去 → 渲染 → 开播 ----
    state.auditionAudioRecipe()
    var rounds = 0
    while rounds < 400 {
        if state.auditionState != .rendering { break }
        try? await Task.sleep(nanoseconds: 50_000_000)
        rounds += 1
    }
    // 播一会儿，进度才不是 0
    try? await Task.sleep(nanoseconds: 2_500_000_000)
    print("真实试听：状态 \(state.auditionState) · 时长 \(String(format: "%.1f", state.auditionDuration)) 秒 · 等了 \(rounds) 轮")
    if case .playing(let progress) = state.auditionState {
        print(String(format: "    进度 %.0f%%（%.1f 秒）", progress * 100, progress * state.auditionDuration))
    }
    let snapshot = (state.auditionState, state.auditionDuration)
    state.stopAudition()

    // ① 待机
    state.auditionState = .idle
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 1000), path: "\(dir)/panel-idle.png",
       title: "设置 · 导出 · 试听待机")

    // ② 播放中（用刚才真跑到的进度）
    state.auditionDuration = snapshot.1 > 0 ? snapshot.1 : 8
    if case .playing(let progress) = snapshot.0 {
        state.auditionState = .playing(progress: progress)
    } else {
        state.auditionState = .playing(progress: 0.3)
    }
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 1000), path: "\(dir)/panel-playing.png",
       title: "设置 · 导出 · 试听播放中")

    state.auditionState = .idle
    try? FileManager.default.removeItem(at: liveURL)
    exit(0)
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
