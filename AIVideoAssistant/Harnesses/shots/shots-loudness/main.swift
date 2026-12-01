//
//  响度标准化：波形对比图 + 设置面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-loudness"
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

// MARK: - 造一段「有起伏的口播」

func makeSpeechLike(path: String, seconds: Double) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = Int(seconds * 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)

    for i in 0..<frames {
        let t = Double(i) / 48000
        // 慢包络（像说话一句一句）+ 一点点抖动
        let envelope = 0.35 + 0.65 * abs(sin(t * 1.6 + 0.4)) * (0.8 + 0.2 * sin(t * 11))
        let syllable = 0.6 + 0.4 * abs(sin(t * 5.3))
        let carrier = sin(2 * .pi * 196 * t) * 0.6 + sin(2 * .pi * 392 * t) * 0.3
            + sin(2 * .pi * 784 * t) * 0.1
        let value = Float(0.12 * envelope * syllable * carrier)
        buffer.floatChannelData![0][i] = value
        buffer.floatChannelData![1][i] = value * 0.92
    }
    try file.write(from: buffer)
    return url
}

/// 转成 dB 再归一化到 0…1：线性刻度下 −33 dBFS 只有 2% 高度，几乎看不见
func bucketsDB(_ samples: [Float], channels: Int, count: Int,
               floorDB: Double = -40, ceilingDB: Double = -5) -> [Float] {
    buckets(samples, channels: channels, count: count).map { peak in
        guard peak > 0 else { return 0 }
        let db = 20 * log10(Double(peak))
        return Float(max(0, min(1, (db - floorDB) / (ceilingDB - floorDB))))
    }
}

func buckets(_ samples: [Float], channels: Int, count: Int) -> [Float] {
    let frames = samples.count / max(1, channels)
    guard frames > 0, count > 0 else { return [] }
    var out = [Float](repeating: 0, count: count)
    for b in 0..<count {
        let from = frames * b / count
        let to = max(from + 1, frames * (b + 1) / count)
        var peak: Float = 0
        for i in from..<min(to, frames) {
            peak = max(peak, abs(samples[i * channels]))
        }
        out[b] = peak
    }
    return out
}

// MARK: - 真实数据

let audioURL = try makeSpeechLike(path: "\(dir)/speech.caf", seconds: 12)
var item = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: 12, assetURL: audioURL)
let build = try await CompositionBuilder.build(items: [item],
                                               renderSize: CGSize(width: 640, height: 360), fps: 30)
guard let pcm = try await AudioMastering.renderPCM(composition: build.composition,
                                                   audioMix: build.audioMix) else {
    print("拿不到 PCM")
    exit(1)
}

let before = LoudnessMeter.measure(samples: pcm.samples, sampleRate: pcm.sampleRate, channels: pcm.channels)
let decision = LoudnessMeter.gain(measured: before, target: -14)
var mastered = pcm.samples
LoudnessMeter.applyGain(&mastered, gainDB: decision.gain)
let after = LoudnessMeter.measure(samples: mastered, sampleRate: pcm.sampleRate, channels: pcm.channels)

print(String(format: "原始 %.2f LUFS / 峰值 %.2f dBFS", before.integrated, before.truePeak))
print(String(format: "增益 %+.2f dB → %.2f LUFS / 峰值 %.2f dBFS",
             decision.gain, after.integrated, after.truePeak))

let width: CGFloat = 940
let height: CGFloat = 596
let scale: CGFloat = 2
let ctx = CGContext(data: nil,
                    width: Int(width * scale), height: Int(height * scale),
                    bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                        | CGBitmapInfo.byteOrder32Little.rawValue)!
ctx.scaleBy(x: scale, y: scale)

// 背景
ctx.setFillColor(CGColor(red: 0.976, green: 0.976, blue: 0.984, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

let pad: CGFloat = 26
let rowH: CGFloat = 196
let gap: CGFloat = 22
let rows: [(String, String, [Float], NSColor, String)] = [
    ("原始素材", String(format: "%.1f LUFS", before.integrated),
     bucketsDB(pcm.samples, channels: pcm.channels, count: 150),
     NSColor(calibratedRed: 0.55, green: 0.58, blue: 0.65, alpha: 1),
     String(format: "真峰值 %.1f dBFS", before.truePeak)),
    ("标准化后", String(format: "%.1f LUFS", after.integrated),
     bucketsDB(mastered, channels: pcm.channels, count: 150),
     NSColor(calibratedRed: 0.16, green: 0.55, blue: 0.86, alpha: 1),
     String(format: "真峰值 %.1f dBFS · 未削波", after.truePeak))
]

func drawText(_ text: String, at point: CGPoint, size: CGFloat,
              color: NSColor, weight: NSFont.Weight = .regular, align: NSTextAlignment = .left) {
    let style = NSMutableParagraphStyle()
    style.alignment = align
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: style
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    ctx.textPosition = point
    CTLineDraw(line, ctx)
}

// 标题
drawText("响度标准化 · 同一段口播", at: CGPoint(x: pad, y: height - 44),
         size: 16, color: NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 1),
         weight: .semibold)
drawText(String(format: "目标 −14 LUFS · 增益 %+.1f dB · 按 BS.1770-4 积分响度", decision.gain),
         at: CGPoint(x: pad, y: height - 64),
         size: 11.5, color: NSColor(calibratedRed: 0.42, green: 0.44, blue: 0.5, alpha: 1))

for (index, row) in rows.enumerated() {
    let top = height - 92 - CGFloat(index) * (rowH + gap)
    let rect = CGRect(x: pad, y: top - rowH, width: width - pad * 2, height: rowH)

    // 卡片
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.fillPath()

    drawText(row.0, at: CGPoint(x: rect.minX + 16, y: rect.maxY - 26),
             size: 12.5, color: NSColor(calibratedRed: 0.2, green: 0.22, blue: 0.27, alpha: 1),
             weight: .medium)

    let lufsColor = row.3
    let lufsLine = CTLineCreateWithAttributedString(NSAttributedString(
        string: row.1,
        attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
                     .foregroundColor: lufsColor]))
    let lufsWidth = CTLineGetBoundsWithOptions(lufsLine, []).width
    ctx.textPosition = CGPoint(x: rect.maxX - 16 - lufsWidth, y: rect.maxY - 27)
    CTLineDraw(lufsLine, ctx)

    drawText(row.4, at: CGPoint(x: rect.minX + 16, y: rect.maxY - 44),
             size: 10, color: NSColor(calibratedRed: 0.55, green: 0.57, blue: 0.63, alpha: 1))

    // 波形：以卡片中线为轴，上下对称
    let waveTop = rect.maxY - 62
    let waveBottom = rect.minY + 16
    let midY = (waveTop + waveBottom) / 2
    let halfHeight = (waveTop - waveBottom) / 2
    let waveLeft = rect.minX + 16
    let waveWidth = rect.width - 32
    let count = row.2.count
    let step = waveWidth / CGFloat(count)

    // 中线
    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.91, blue: 0.93, alpha: 1))
    ctx.setLineWidth(1)
    ctx.move(to: CGPoint(x: waveLeft, y: midY))
    ctx.addLine(to: CGPoint(x: waveLeft + waveWidth, y: midY))
    ctx.strokePath()

    ctx.setFillColor(row.3.withAlphaComponent(0.85).cgColor)
    for i in 0..<count {
        let value = CGFloat(min(1, row.2[i]))
        let barHeight = max(1, value * halfHeight)
        let x = waveLeft + CGFloat(i) * step
        ctx.fill(CGRect(x: x, y: midY - barHeight, width: max(1, step - 1), height: barHeight * 2))
    }

    // 卡片描边
    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.91, blue: 0.93, alpha: 1))
    ctx.setLineWidth(1)
    ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                       cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.strokePath()
}

// 底部结论条
let footer = CGRect(x: pad, y: 18, width: width - pad * 2, height: 34)
ctx.setFillColor(CGColor(red: 0.92, green: 0.96, blue: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: footer, cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()
drawText(String(format: "导出时把整条混音渲染成 PCM，按目标补 %+.1f dB 再软膝限幅；真峰值卡在 −1 dBFS 以下，编码后不会削波", decision.gain),
         at: CGPoint(x: footer.minX + 14, y: footer.midY - 6),
         size: 11, color: NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.7, alpha: 1))

if let png = ctx.makeImage(),
   let data = NSBitmapImageRep(cgImage: png).representation(using: .png, properties: [:]) {
    try? data.write(to: URL(fileURLWithPath: "\(dir)/compare.png"))
    print("📸 \(dir)/compare.png \(Int(width * scale))x\(Int(height * scale))")
}

// MARK: - 设置面板

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let state = AppState.shared
    state.timeline = [item]
    state.selectedItemIDs = [item.id]
    state.updateExportSettings { $0.loudness = .streaming }

    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    },
           size: NSSize(width: 660, height: 620),
           path: "\(dir)/panel.png", title: "设置 · 导出 · 响度")
    exit(0)
}
