//
//  三段均衡：设置面板截图 + 频响曲线
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-eq"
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

// MARK: - 频响曲线

let rate = 48000.0
let hp = Equalizer.Biquad.highPass(hz: 80, sampleRate: rate, q: 0.707)
let pk = Equalizer.Biquad.peaking(hz: 2500, gainDB: 4, sampleRate: rate, q: 1.0)
let hs = Equalizer.Biquad.highShelf(hz: 8000, gainDB: 3, sampleRate: rate)

let width: CGFloat = 980
let height: CGFloat = 560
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

func drawText(_ text: String, at point: CGPoint, size: CGFloat, color: NSColor,
              weight: NSFont.Weight = .regular) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    ctx.textPosition = point
    CTLineDraw(line, ctx)
}

let ink = NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 1)
let muted = NSColor(calibratedRed: 0.44, green: 0.46, blue: 0.52, alpha: 1)

drawText("三段均衡的频响：低切 80 Hz · 中频 +4 dB @ 2.5 kHz · 高架 +3 dB @ 8 kHz",
         at: CGPoint(x: 34, y: height - 42), size: 16, color: ink, weight: .semibold)
drawText("每段都是 RBJ cookbook 的标准 biquad，级联后总响应就是三段相加",
         at: CGPoint(x: 34, y: height - 62), size: 11.5, color: muted)

let plot = CGRect(x: 70, y: 110, width: width - 116, height: 310)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: plot, cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()

let minDB = -24.0
let maxDB = 12.0
let fMin = 20.0
let fMax = 20000.0

func xFor(_ hz: Double) -> CGFloat {
    let t = (log10(hz) - log10(fMin)) / (log10(fMax) - log10(fMin))
    return plot.minX + plot.width * CGFloat(t)
}
func yFor(_ db: Double) -> CGFloat {
    plot.minY + plot.height * CGFloat((db - minDB) / (maxDB - minDB))
}

// 网格
ctx.setStrokeColor(CGColor(red: 0.90, green: 0.91, blue: 0.93, alpha: 1))
ctx.setLineWidth(1)
for db in stride(from: -20.0, through: 10.0, by: 10.0) {
    ctx.move(to: CGPoint(x: plot.minX, y: yFor(db)))
    ctx.addLine(to: CGPoint(x: plot.maxX, y: yFor(db)))
    ctx.strokePath()
    drawText(String(format: "%+.0f", db), at: CGPoint(x: 34, y: yFor(db) - 5),
             size: 10, color: muted)
}
let ticks: [(Double, String)] = [(20, "20"), (50, "50"), (100, "100"), (200, "200"),
                                 (500, "500"), (1000, "1k"), (2000, "2k"),
                                 (5000, "5k"), (10000, "10k"), (20000, "20k")]
for (hz, label) in ticks {
    let x = xFor(hz)
    ctx.move(to: CGPoint(x: x, y: plot.minY))
    ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
    ctx.strokePath()
    drawText(label, at: CGPoint(x: x - 8, y: plot.minY - 18), size: 10, color: muted)
}

// 0 dB 参考线
ctx.setStrokeColor(CGColor(red: 0.72, green: 0.74, blue: 0.78, alpha: 1))
ctx.setLineWidth(1)
ctx.setLineDash(phase: 0, lengths: [4, 4])
ctx.move(to: CGPoint(x: plot.minX, y: yFor(0)))
ctx.addLine(to: CGPoint(x: plot.maxX, y: yFor(0)))
ctx.strokePath()
ctx.setLineDash(phase: 0, lengths: [])

func total(_ hz: Double) -> Double {
    hp.magnitudeDB(atHz: hz, sampleRate: rate)
        + pk.magnitudeDB(atHz: hz, sampleRate: rate)
        + hs.magnitudeDB(atHz: hz, sampleRate: rate)
}

// 只画总响应：三段里某一频点上通常只有一段非零，单段曲线会和总响应完全重合，
// 叠在一起反而看不清。关键频率改成竖直标注
let totalColor = NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.86, alpha: 1)
ctx.setStrokeColor(totalColor.cgColor)
ctx.setLineWidth(2.8)
ctx.setLineJoin(.round)
var first = true
var hz = fMin
while hz <= fMax {
    let p = CGPoint(x: xFor(hz), y: yFor(total(hz)))
    if first { ctx.move(to: p); first = false } else { ctx.addLine(to: p) }
    hz *= 1.01
}
ctx.strokePath()

// 关键点标注。每个点单独给偏移：曲线在这三处的斜率方向不同，
// 统一往右上放会和曲线叠在一起
let marks: [(hz: Double, title: String, dx: CGFloat, dy: CGFloat)] = [
    (80, "低切 −3.0 dB", -104, -28),
    (2500, "中频 +4.0 dB", 8, 14),
    (8000, "高架 +1.5 dB（拐点）", 8, -28)
]
for mark in marks {
    let db = total(mark.hz)
    let x = xFor(mark.hz)
    let y = yFor(db)

    ctx.setStrokeColor(CGColor(red: 0.16, green: 0.48, blue: 0.86, alpha: 0.28))
    ctx.setLineWidth(1)
    ctx.setLineDash(phase: 0, lengths: [3, 3])
    ctx.move(to: CGPoint(x: x, y: plot.minY))
    ctx.addLine(to: CGPoint(x: x, y: y))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: x - 4.5, y: y - 4.5, width: 9, height: 9))
    ctx.setStrokeColor(totalColor.cgColor)
    ctx.setLineWidth(2)
    ctx.strokeEllipse(in: CGRect(x: x - 4.5, y: y - 4.5, width: 9, height: 9))

    drawText(mark.title, at: CGPoint(x: x + mark.dx, y: y + mark.dy),
             size: 11, color: ink, weight: .medium)
}

// 图例（只一条）
let legendY = plot.maxY + 26
ctx.setStrokeColor(totalColor.cgColor)
ctx.setLineWidth(2.8)
ctx.move(to: CGPoint(x: 70, y: legendY + 4))
ctx.addLine(to: CGPoint(x: 92, y: legendY + 4))
ctx.strokePath()
drawText("总响应（三段级联）", at: CGPoint(x: 98, y: legendY), size: 11.5, color: ink, weight: .medium)
drawText("三段各自只在自己的频段内偏离 0 dB，所以单段曲线会和总响应重合，这里不单独画",
         at: CGPoint(x: 98, y: legendY - 14), size: 9.5, color: muted)

// 结论条
let footer = CGRect(x: 34, y: 30, width: width - 68, height: 46)
ctx.setFillColor(CGColor(red: 0.92, green: 0.96, blue: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: footer, cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()
drawText("低切把 60–120 Hz 的空调声 / 桌面震动切掉，中频提 2.5 kHz 让辅音更清楚，高架按素材决定提空气感还是压齿音",
         at: CGPoint(x: footer.minX + 14, y: footer.midY + 4),
         size: 11, color: NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.7, alpha: 1))
drawText("三段都在同一条 PCM 链上，排在降噪之前：先切掉低频，降噪不用再估那一段",
         at: CGPoint(x: footer.minX + 14, y: footer.midY - 13),
         size: 10.5, color: NSColor(calibratedRed: 0.36, green: 0.52, blue: 0.7, alpha: 1))

if let png = ctx.makeImage(),
   let data = NSBitmapImageRep(cgImage: png).representation(using: .png, properties: [:]) {
    try? data.write(to: URL(fileURLWithPath: "\(dir)/response.png"))
    print("📸 \(dir)/response.png \(Int(width * scale))x\(Int(height * scale))")
}

// MARK: - 设置面板

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let state = AppState.shared
    state.timeline = []
    state.updateExportSettings { settings in
        settings.equalizer.enabled = true
        settings.equalizer.lowCutHz = 80
        settings.equalizer.midGainDB = 4
        settings.equalizer.highGainDB = 3
        settings.denoise = .medium
        settings.noiseSample = NoiseSample(start: 1.2, end: 2.6)
    }

    print("均衡 enabled = \(state.currentProject.settings.equalizer.enabled)")
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 900), path: "\(dir)/panel.png", title: "设置 · 导出")

    // 均衡关掉时的样子（折叠状态）
    state.updateExportSettings { $0.equalizer.enabled = false }
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 900), path: "\(dir)/panel-collapsed.png", title: "设置 · 均衡关闭")

    exit(0)
}
