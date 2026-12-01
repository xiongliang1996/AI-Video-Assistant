//
//  降噪：三档波形对比 + 设置面板截图
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-denoise"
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

// MARK: - 造一段带底噪的口播

let period = 3.0          // 每 3 秒一个「说 1.8 秒 + 停 1.2 秒」的周期
let voicedSpan = 1.8

func makeNoisySpeech(path: String, seconds: Double) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = Int(seconds * 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)

    for c in 0..<2 {
        var state: UInt64 = 20261128 &+ UInt64(c &* 7919)
        for i in 0..<frames {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u = Double((state >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
            // 底噪：白噪声 + 一点低频嗡声（像空调）
            var value = (u * 2 - 1) * 0.022
            let t = Double(i) / 48000
            value += 0.006 * sin(2 * .pi * 50 * t)

            let phase = t.truncatingRemainder(dividingBy: period)
            if phase < voicedSpan {
                // 说话：慢包络 + 音节抖动 + 三个谐波
                let local = phase / voicedSpan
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
    return url
}

/// 按周期把样本分成「说话」与「停顿」两堆，各自算平均电平
func levels(_ samples: [Float], channels: Int) -> (voice: Double, noise: Double) {
    let ch = max(1, channels)
    let frames = samples.count / ch
    var voiceSum = 0.0, voiceCount = 0
    var noiseSum = 0.0, noiseCount = 0
    for i in 0..<frames {
        let t = Double(i) / 48000
        let phase = t.truncatingRemainder(dividingBy: period)
        // 跳过段边界 60 ms，避免过渡被算进任何一边
        if phase < 0.06 || (phase > voicedSpan - 0.06 && phase < voicedSpan + 0.06) { continue }
        var energy = 0.0
        for c in 0..<ch {
            let v = Double(samples[i * ch + c])
            energy += v * v
        }
        energy /= Double(ch)
        if phase < voicedSpan {
            voiceSum += energy
            voiceCount += 1
        } else {
            noiseSum += energy
            noiseCount += 1
        }
    }
    let voice = voiceCount > 0 ? 10 * log10(voiceSum / Double(voiceCount)) : -.infinity
    let noise = noiseCount > 0 ? 10 * log10(noiseSum / Double(noiseCount)) : -.infinity
    return (voice, noise)
}

/// 每桶算 RMS 再转 dB 归一化。
/// 不用峰值：峰值受单个样本影响，底噪和人声只差 6 dB，图上分不开
func bucketsDB(_ samples: [Float], channels: Int, count: Int,
               floorDB: Double = -55, ceilingDB: Double = -22) -> [Float] {
    let ch = max(1, channels)
    let frames = samples.count / ch
    guard frames > 0, count > 0 else { return [] }
    var out = [Float](repeating: 0, count: count)
    for b in 0..<count {
        let from = frames * b / count
        let to = max(from + 1, frames * (b + 1) / count)
        var sum = 0.0
        var n = 0
        for i in from..<min(to, frames) {
            for c in 0..<ch {
                let v = Double(samples[i * ch + c])
                sum += v * v
            }
            n += ch
        }
        guard n > 0, sum > 0 else { continue }
        let db = 10 * log10(sum / Double(n))
        out[b] = Float(max(0, min(1, (db - floorDB) / (ceilingDB - floorDB))))
    }
    return out
}

// MARK: - 真跑一遍降噪

let seconds = 12.0
let audioURL = try makeNoisySpeech(path: "\(dir)/noisy.caf", seconds: seconds)
let item = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: seconds, assetURL: audioURL)
let build = try await CompositionBuilder.build(items: [item],
                                               renderSize: CGSize(width: 640, height: 360), fps: 30)
guard let pcm = try await AudioMastering.renderPCM(composition: build.composition,
                                                   audioMix: build.audioMix) else {
    print("拿不到 PCM")
    exit(1)
}

let originalLevels = levels(pcm.samples, channels: pcm.channels)
var rows: [(String, String, [Float], NSColor, String)] = []

rows.append(("原始素材",
             String(format: "底噪 %.1f", originalLevels.noise),
             bucketsDB(pcm.samples, channels: pcm.channels, count: 200),
             NSColor(calibratedRed: 0.55, green: 0.58, blue: 0.65, alpha: 1),
             String(format: "人声 %.1f dBFS · 信噪比 %.1f dB",
                    originalLevels.voice, originalLevels.voice - originalLevels.noise)))

for level in [DenoiseLevel.medium, .strong] {
    let (cleaned, report) = SpectralDenoiser.denoise(samples: pcm.samples,
                                                     channels: pcm.channels,
                                                     level: level)
    let after = levels(cleaned, channels: pcm.channels)
    print(String(format: "%@：底噪 %.1f → %.1f dBFS（%.1f dB），人声 %.1f → %.1f dBFS，%@",
                 level.label, originalLevels.noise, after.noise,
                 originalLevels.noise - after.noise,
                 originalLevels.voice, after.voice,
                 report?.summary ?? ""))
    rows.append((level.label + "降噪",
                 String(format: "底噪 %.1f", after.noise),
                 bucketsDB(cleaned, channels: pcm.channels, count: 200),
                 NSColor(calibratedRed: 0.16, green: 0.55, blue: 0.86, alpha: 1),
                 String(format: "人声 %.1f dBFS · 信噪比 %.1f dB（原来 %.1f）",
                        after.voice, after.voice - after.noise,
                        originalLevels.voice - originalLevels.noise)))
}

let width: CGFloat = 960
let height: CGFloat = 700
let scale: CGFloat = 2
let ctx = CGContext(data: nil,
                    width: Int(width * scale), height: Int(height * scale),
                    bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                        | CGBitmapInfo.byteOrder32Little.rawValue)!
ctx.scaleBy(x: scale, y: scale)

ctx.setFillColor(CGColor(red: 0.976, green: 0.976, blue: 0.984, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

let pad: CGFloat = 26
let rowH: CGFloat = 152
let gap: CGFloat = 16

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

drawText("谱减降噪 · 同一段口播（每 3 秒说 1.8 秒、停 1.2 秒）",
         at: CGPoint(x: pad, y: height - 42),
         size: 16, color: NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 1),
         weight: .semibold)
drawText("STFT 1024 / hop 256 · 噪声谱取整段最安静 20% 的分位 · 维纳增益 + 增益下限",
         at: CGPoint(x: pad, y: height - 62),
         size: 11.5, color: NSColor(calibratedRed: 0.42, green: 0.44, blue: 0.5, alpha: 1))

for (index, row) in rows.enumerated() {
    let top = height - 90 - CGFloat(index) * (rowH + gap)
    let rect = CGRect(x: pad, y: top - rowH, width: width - pad * 2, height: rowH)

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.fillPath()

    drawText(row.0, at: CGPoint(x: rect.minX + 16, y: rect.maxY - 25),
             size: 12.5, color: NSColor(calibratedRed: 0.2, green: 0.22, blue: 0.27, alpha: 1),
             weight: .medium)

    let valueLine = CTLineCreateWithAttributedString(NSAttributedString(
        string: row.1,
        attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
                     .foregroundColor: row.3]))
    let valueWidth = CTLineGetBoundsWithOptions(valueLine, []).width
    ctx.textPosition = CGPoint(x: rect.maxX - 16 - valueWidth, y: rect.maxY - 26)
    CTLineDraw(valueLine, ctx)

    drawText(row.4, at: CGPoint(x: rect.minX + 16, y: rect.maxY - 42),
             size: 10, color: NSColor(calibratedRed: 0.55, green: 0.57, blue: 0.63, alpha: 1))

    let waveTop = rect.maxY - 58
    let waveBottom = rect.minY + 14
    let midY = (waveTop + waveBottom) / 2
    let halfHeight = (waveTop - waveBottom) / 2
    let waveLeft = rect.minX + 16
    let waveWidth = rect.width - 32
    let count = row.2.count
    let step = waveWidth / CGFloat(count)

    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.91, blue: 0.93, alpha: 1))
    ctx.setLineWidth(1)
    ctx.move(to: CGPoint(x: waveLeft, y: midY))
    ctx.addLine(to: CGPoint(x: waveLeft + waveWidth, y: midY))
    ctx.strokePath()

    ctx.setFillColor(row.3.withAlphaComponent(0.85).cgColor)
    for i in 0..<count {
        let value = CGFloat(min(1, row.2[i]))
        let barHeight = max(0.6, value * halfHeight)
        let x = waveLeft + CGFloat(i) * step
        ctx.fill(CGRect(x: x, y: midY - barHeight, width: max(1, step - 1), height: barHeight * 2))
    }

    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.91, blue: 0.93, alpha: 1))
    ctx.setLineWidth(1)
    ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                       cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.strokePath()
}

let footer = CGRect(x: pad, y: 18, width: width - pad * 2, height: 34)
ctx.setFillColor(CGColor(red: 0.92, green: 0.96, blue: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: footer, cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()
drawText("波形按每段 RMS 转 dB 绘制（−55…−22 dBFS）· 线性刻度下 −38 dBFS 的底噪只有 1% 高，根本看不出来",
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
    state.updateExportSettings { $0.denoise = .medium }

    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 620), path: "\(dir)/panel.png", title: "设置 · 导出")

    exit(0)
}
