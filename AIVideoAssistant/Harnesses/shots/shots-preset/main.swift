//
//  导出预设（画面 + 音频前处理）：设置面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-preset"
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

var finished = false

Task { @MainActor in
    defer { finished = true }

    // 预设文件指到临时目录，不碰真实配置
    let liveURL = URL(fileURLWithPath: "\(dir)/live-presets.json")
    try? FileManager.default.removeItem(at: liveURL)
    ExportPresetStore.overrideURL = liveURL

    let state = AppState.shared

    // 造一条「自定义 + 带音频」的预设，展示波形角标
    let custom = ExportPresetLibrary.makePreset(
        name: "客户交付",
        settings: ExportSettings(resolution: .vertical1080, fps: 30,
                                 format: .mp4, quality: .best, fillMode: .fill),
        avoiding: [],
        audio: AudioRecipe(loudness: .podcast, denoise: .light,
                           equalizer: EqualizerSettings(enabled: true, lowCutHz: 100),
                           compressor: CompressorSettings(enabled: true, thresholdDB: -18, ratio: 4)))
    state.customExportPresets = [custom]
    ExportPresetStore.save(state.customExportPresets)

    // ① 切到口播预设：胶囊高亮 + 标题旁显示音频摘要
    if let talkingHead = ExportPresetLibrary.builtins.first(where: { $0.name == "口播 1080p" }) {
        state.applyExportPreset(talkingHead)
    }
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 1000), path: "\(dir)/panel-talkinghead.png",
       title: "设置 · 导出 · 口播预设")

    // ② 切到自定义带音频预设
    if let first = state.customExportPresets.first {
        state.applyExportPreset(first)
    }
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 1000), path: "\(dir)/panel-custom.png",
       title: "设置 · 导出 · 自定义预设")

    // ③ 手调成「纯画面」状态：不匹配任何带音频的预设，回到「横屏 1080p」
    var plain = ExportSettings(resolution: .r1080p, fps: 30, format: .mp4,
                               quality: .high, fillMode: .fit)
    plain.loudness = .off
    plain.denoise = .off
    var project = state.currentProject
    project.settings = plain
    state.currentProject = project
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 1000), path: "\(dir)/panel-plain.png",
       title: "设置 · 导出 · 纯画面预设")

    // 清理
    try? FileManager.default.removeItem(at: liveURL)
    exit(0)
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
