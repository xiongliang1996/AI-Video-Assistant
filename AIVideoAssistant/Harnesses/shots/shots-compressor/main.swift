//
//  压缩：静态曲线 + 电平包络前后对比 + 设置面板
//

import SwiftUI
import AppKit
import AVFoundation
import CoreText

let dir = "/tmp/aiva-pip/shots-compressor"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

let ink = NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 1)
let muted = NSColor(calibratedRed: 0.44, green: 0.46, blue: 0.52, alpha: 1)
let accent = NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.7, alpha: 1)
let curveColor = NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.86, alpha: 1)
let inputColor = NSColor(calibratedRed: 0.58, green: 0.6, blue: 0.66, alpha: 1)

func drawText(_ ctx: CGContext, _ text: String, at point: CGPoint, size: CGFloat,
              color: NSColor, weight: NSFont.Weight = .regular) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    ctx.textPosition = point
    CTLineDraw(line, ctx)
}

func makeContext(_ width: CGFloat, _ height: CGFloat) -> CGContext {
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
    return ctx
}

func save(_ ctx: CGContext, _ path: String) {
    if let png = ctx.makeImage(),
       let data = NSBitmapImageRep(cgImage: png).representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: path))
        print("📸 \(path)")
    }
}

/// 两行文字 + 白色底衬。包络图里标注落在浅灰填充上，不垫底会看不清
func labelBox(_ ctx: CGContext, title: String, value: String, at point: CGPoint) {
    func width(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return CGFloat(w)
    }
    let boxWidth = max(width(title, 10, .regular), width(value, 12.5, .semibold)) + 12
    let box = CGRect(x: point.x - 6, y: point.y - 4, width: boxWidth, height: 32)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
    ctx.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
    ctx.fillPath()
    drawText(ctx, title, at: CGPoint(x: point.x, y: point.y + 13), size: 10, color: muted)
    drawText(ctx, value, at: point, size: 12.5, color: ink, weight: .semibold)
}

func footerBox(_ ctx: CGContext, width: CGFloat, lines: [String]) {
    let box = CGRect(x: 34, y: 30, width: width - 68, height: CGFloat(18 * lines.count) + 26)
    ctx.setFillColor(CGColor(red: 0.92, green: 0.96, blue: 1, alpha: 1))
    ctx.addPath(CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.fillPath()
    for (i, line) in lines.enumerated() {
        let color = i == 0 ? accent : NSColor(calibratedRed: 0.36, green: 0.52, blue: 0.7, alpha: 1)
        drawText(ctx, line, at: CGPoint(x: box.minX + 14, y: box.maxY - 26 - CGFloat(i) * 18),
                 size: i == 0 ? 11 : 10.5, color: color)
    }
}

let threshold = -20.0
let ratio = 4.0
let slope = 1 - 1 / ratio
let knee = CompressorSettings.kneeDB

// ═══════════════════════════════════════════════════
// 图 1：静态曲线
// ═══════════════════════════════════════════════════

do {
    let width: CGFloat = 980
    let height: CGFloat = 620
    let ctx = makeContext(width, height)

    drawText(ctx, "压缩的静态曲线：门限 −20 dBFS · 4:1 · 软膝 6 dB",
             at: CGPoint(x: 34, y: height - 42), size: 16, color: ink, weight: .semibold)
    drawText(ctx, "横轴是进压缩器的电平，纵轴是出来的电平。门限以下照原样过，以上按 1/4 斜率走",
             at: CGPoint(x: 34, y: height - 62), size: 11.5, color: muted)

    let plot = CGRect(x: 74, y: 168, width: width - 128, height: 330)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.addPath(CGPath(roundedRect: plot, cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.fillPath()

    let minDB = -48.0
    let maxDB = 0.0
    func xFor(_ v: Double) -> CGFloat { plot.minX + plot.width * CGFloat((v - minDB) / (maxDB - minDB)) }
    func yFor(_ v: Double) -> CGFloat { plot.minY + plot.height * CGFloat((v - minDB) / (maxDB - minDB)) }

    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.91, blue: 0.94, alpha: 1))
    ctx.setLineWidth(1)
    for v in stride(from: -48.0, through: 0.0, by: 6.0) {
        ctx.move(to: CGPoint(x: xFor(v), y: plot.minY))
        ctx.addLine(to: CGPoint(x: xFor(v), y: plot.maxY))
        ctx.move(to: CGPoint(x: plot.minX, y: yFor(v)))
        ctx.addLine(to: CGPoint(x: plot.maxX, y: yFor(v)))
    }
    ctx.strokePath()

    for v in stride(from: -48.0, through: 0.0, by: 12.0) {
        drawText(ctx, String(format: "%.0f", v), at: CGPoint(x: xFor(v) - 9, y: plot.minY - 18),
                 size: 10, color: muted)
        drawText(ctx, String(format: "%.0f", v), at: CGPoint(x: plot.minX - 30, y: yFor(v) - 5),
                 size: 10, color: muted)
    }
    drawText(ctx, "输入 dBFS", at: CGPoint(x: plot.midX - 24, y: plot.minY - 38), size: 10.5, color: muted)
    ctx.saveGState()
    ctx.translateBy(x: 24, y: plot.midY + 24)
    ctx.rotate(by: -.pi / 2)
    drawText(ctx, "输出 dBFS", at: .zero, size: 10.5, color: muted)
    ctx.restoreGState()

    let kneeLow = threshold - knee / 2
    let kneeHigh = threshold + knee / 2
    ctx.setFillColor(CGColor(red: 1, green: 0.86, blue: 0.55, alpha: 0.22))
    ctx.fill(CGRect(x: xFor(kneeLow), y: plot.minY,
                    width: xFor(kneeHigh) - xFor(kneeLow), height: plot.height))
    drawText(ctx, "软膝 6 dB", at: CGPoint(x: xFor(kneeLow) + 6, y: plot.maxY - 18),
             size: 9.5, color: NSColor(calibratedRed: 0.72, green: 0.5, blue: 0.1, alpha: 1))

    ctx.setStrokeColor(CGColor(red: 0.62, green: 0.65, blue: 0.7, alpha: 1))
    ctx.setLineWidth(1.4)
    ctx.setLineDash(phase: 0, lengths: [5, 4])
    ctx.move(to: CGPoint(x: xFor(minDB), y: yFor(minDB)))
    ctx.addLine(to: CGPoint(x: xFor(maxDB), y: yFor(maxDB)))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])

    ctx.setStrokeColor(curveColor.cgColor)
    ctx.setLineWidth(2.8)
    ctx.setLineJoin(.round)
    var first = true
    var v = minDB
    while v <= maxDB {
        let gr = Compressor.gainReduction(levelDB: v, threshold: threshold, slope: slope, knee: knee)
        let p = CGPoint(x: xFor(v), y: yFor(v + gr))
        if first { ctx.move(to: p); first = false } else { ctx.addLine(to: p) }
        v += 0.25
    }
    ctx.strokePath()

    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.4, blue: 0.3, alpha: 0.55))
    ctx.setLineWidth(1.2)
    ctx.setLineDash(phase: 0, lengths: [3, 3])
    ctx.move(to: CGPoint(x: xFor(threshold), y: plot.minY))
    ctx.addLine(to: CGPoint(x: xFor(threshold), y: plot.maxY))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    drawText(ctx, "门限 −20", at: CGPoint(x: xFor(threshold) + 6, y: plot.minY + 8),
             size: 9.5, color: NSColor(calibratedRed: 0.78, green: 0.32, blue: 0.24, alpha: 1))

    let marks: [(input: Double, title: String, dx: CGFloat, dy: CGFloat)] = [
        (-8, "输入 −8 → 输出 −17（压 9 dB）", -150, 26),
        (-26, "门限以下原样通过", 10, -22)
    ]
    for mark in marks {
        let gr = Compressor.gainReduction(levelDB: mark.input, threshold: threshold, slope: slope, knee: knee)
        let p = CGPoint(x: xFor(mark.input), y: yFor(mark.input + gr))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
        ctx.setStrokeColor(curveColor.cgColor)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
        drawText(ctx, mark.title, at: CGPoint(x: p.x + mark.dx, y: p.y + mark.dy),
                 size: 11, color: ink, weight: .medium)
    }

    let legendY = plot.maxY + 24
    ctx.setStrokeColor(curveColor.cgColor)
    ctx.setLineWidth(2.8)
    ctx.move(to: CGPoint(x: 78, y: legendY + 4))
    ctx.addLine(to: CGPoint(x: 100, y: legendY + 4))
    ctx.strokePath()
    drawText(ctx, "压缩后的输入输出关系", at: CGPoint(x: 106, y: legendY), size: 11.5,
             color: ink, weight: .medium)

    ctx.setStrokeColor(CGColor(red: 0.62, green: 0.65, blue: 0.7, alpha: 1))
    ctx.setLineWidth(1.4)
    ctx.setLineDash(phase: 0, lengths: [5, 4])
    ctx.move(to: CGPoint(x: 300, y: legendY + 4))
    ctx.addLine(to: CGPoint(x: 322, y: legendY + 4))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    drawText(ctx, "不压缩时的 1:1", at: CGPoint(x: 328, y: legendY), size: 11.5,
             color: ink, weight: .medium)

    footerBox(ctx, width: width, lines: [
        "门限以下完全不动；门限以上超出多少就压掉 3/4。软膝让「刚好超过门限」的字不会被硬折出一道棱",
        "导出时还会叠加自动补偿（取有压缩的帧上的中位数），所以响的那段回到原电平、轻的那段被抬上来——曲线整体上移",
        "补偿量不是「门限 × 斜率」算出来的常数：它跟着素材走，素材越平均补偿越小"
    ])

    save(ctx, "\(dir)/curve.png")
}

// ═══════════════════════════════════════════════════
// 图 2：电平包络前后对比
// ═══════════════════════════════════════════════════

do {
    let rate = 48000.0
    // 造一段「口播」：0.4 秒一个音节，幅度在 0.5 / 0.05 之间跳
    let syllables: [Double] = [0.50, 0.12, 0.34, 0.07, 0.26, 0.05,
                               0.44, 0.10, 0.30, 0.06, 0.22, 0.08]
    let seconds = 4.8
    let frames = Int(rate * seconds)
    var input = [Float](repeating: 0, count: frames)
    for i in 0..<frames {
        let t = Double(i) / rate
        let slot = Int(t / 0.4)
        guard slot < syllables.count else { break }
        let local = t - Double(slot) * 0.4
        guard local < 0.2 else { continue }
        // 20 ms 淡入淡出，避免起停的咔声
        let fade = min(1.0, min(local, 0.2 - local) / 0.02)
        input[i] = Float(syllables[slot] * fade * sin(2 * .pi * 1000 * t))
    }

    var output = input
    var settings = CompressorSettings()
    settings.enabled = true
    settings.thresholdDB = threshold
    settings.ratio = ratio
    let report = Compressor.process(&output, channels: 1, settings: settings, sampleRate: rate)
    print(String(format: "  包络测试：补偿 %.2f dB，最大压 %.2f dB",
                 report?.makeupDB ?? 0, report?.maxReductionDB ?? 0))

    // 10 ms 窗取峰值，转 dBFS
    let win = Int(rate * 0.01)
    func envelope(_ s: [Float]) -> [Double] {
        var out: [Double] = []
        var i = 0
        while i + win <= s.count {
            var p = 0.0
            for j in i..<(i + win) { p = max(p, abs(Double(s[j]))) }
            out.append(p > 0 ? 20 * log10(p) : -60)
            i += win
        }
        return out
    }
    let inEnv = envelope(input)
    let outEnv = envelope(output)

    let width: CGFloat = 980
    let height: CGFloat = 620
    let ctx = makeContext(width, height)

    drawText(ctx, "同一段口播压缩前后的电平包络",
             at: CGPoint(x: 34, y: height - 42), size: 16, color: ink, weight: .semibold)
    drawText(ctx, "音节幅度在 −26 到 −6 dBFS 之间跳。压缩把响的拉下来、把轻的抬上去，字与字的差距从 20 dB 收到 10 dB 上下",
             at: CGPoint(x: 34, y: height - 62), size: 11.5, color: muted)

    let plot = CGRect(x: 74, y: 168, width: width - 128, height: 330)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.addPath(CGPath(roundedRect: plot, cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.fillPath()

    let minDB = -50.0
    let maxDB = 0.0
    func xFor(_ index: Int) -> CGFloat {
        plot.minX + plot.width * CGFloat(Double(index) / Double(max(1, inEnv.count - 1)))
    }
    func yFor(_ v: Double) -> CGFloat {
        plot.minY + plot.height * CGFloat((max(minDB, v) - minDB) / (maxDB - minDB))
    }

    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.91, blue: 0.94, alpha: 1))
    ctx.setLineWidth(1)
    for v in stride(from: -50.0, through: 0.0, by: 10.0) {
        ctx.move(to: CGPoint(x: plot.minX, y: yFor(v)))
        ctx.addLine(to: CGPoint(x: plot.maxX, y: yFor(v)))
        drawText(ctx, String(format: "%.0f", v), at: CGPoint(x: plot.minX - 28, y: yFor(v) - 5),
                 size: 10, color: muted)
    }
    for s in stride(from: 0.0, through: 4.8, by: 0.8) {
        let x = plot.minX + plot.width * CGFloat(s / 4.8)
        ctx.move(to: CGPoint(x: x, y: plot.minY))
        ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
        drawText(ctx, String(format: "%.1fs", s), at: CGPoint(x: x - 10, y: plot.minY - 18),
                 size: 10, color: muted)
    }
    ctx.strokePath()
    drawText(ctx, "dBFS", at: CGPoint(x: plot.minX - 40, y: plot.maxY + 6), size: 10, color: muted)

    // 输入画成浅灰填充 + 细轮廓，输出用蓝线压在它上面。
    // 只画两条线的话，重合段灰线完全被盖住，看不出「原来是多高」
    let area = CGMutablePath()
    area.move(to: CGPoint(x: xFor(0), y: plot.minY))
    for i in 0..<inEnv.count {
        area.addLine(to: CGPoint(x: xFor(i), y: yFor(inEnv[i])))
    }
    area.addLine(to: CGPoint(x: xFor(inEnv.count - 1), y: plot.minY))
    area.closeSubpath()
    ctx.setFillColor(CGColor(red: 0.58, green: 0.6, blue: 0.66, alpha: 0.22))
    ctx.addPath(area)
    ctx.fillPath()

    func stroke(_ env: [Double], color: NSColor, width: CGFloat) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        var first = true
        for i in 0..<env.count {
            let p = CGPoint(x: xFor(i), y: yFor(env[i]))
            if first { ctx.move(to: p); first = false } else { ctx.addLine(to: p) }
        }
        ctx.strokePath()
    }
    stroke(inEnv, color: inputColor, width: 1.4)
    stroke(outEnv, color: curveColor, width: 2.4)

    // 每个音节的输入 / 输出峰值，用来标出最响和最轻那两个字各净变多少。
    // 量音节后段（起头 120 ms 之后）：起头那 8 ms 本来就是故意不压的，
    // 更早还压着上一个字的释放尾巴，两头都会让数字偏小
    var slots: [(input: Double, output: Double, index: Int)] = []
    for k in 0..<syllables.count {
        let from = Int((Double(k) * 0.4 + 0.12) / 0.01)
        let to = min(inEnv.count, Int((Double(k) * 0.4 + 0.17) / 0.01))
        guard from < to else { break }
        var inPeak = -60.0
        var peakIndex = from
        for i in from..<to {
            if inEnv[i] > inPeak { inPeak = inEnv[i]; peakIndex = i }
        }
        // 输出必须取**同一个时刻**的值：取整段最大值会拿到字头那几毫秒
        // （启动还没到位），算出来的变化量偏小
        slots.append((inPeak, outEnv[peakIndex], peakIndex))
    }

    func callout(_ slot: (input: Double, output: Double, index: Int)?,
                 title: String, above: Bool) {
        guard let slot else { return }
        let delta = slot.output - slot.input
        let x = xFor(slot.index)
        let y = yFor(slot.output)
        ctx.setStrokeColor(CGColor(red: 0.16, green: 0.48, blue: 0.86, alpha: 0.35))
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.move(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x, y: above ? y + 30 : y - 30))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        let textY = above ? y + 34 : y - 48
        let anchorX = min(max(x - 22, plot.minX + 4), plot.maxX - 96)
        labelBox(ctx, title: title, value: String(format: "%+.1f dB", delta),
                 at: CGPoint(x: anchorX, y: textY))
    }
    callout(slots.max { $0.input < $1.input }, title: "最响的字", above: true)
    callout(slots.min { $0.input < $1.input }, title: "最轻的字", above: false)

    let legendY = plot.maxY + 24
    ctx.setFillColor(CGColor(red: 0.58, green: 0.6, blue: 0.66, alpha: 0.22))
    ctx.fill(CGRect(x: 78, y: legendY - 1, width: 22, height: 11))
    ctx.setStrokeColor(inputColor.cgColor)
    ctx.setLineWidth(1.4)
    ctx.move(to: CGPoint(x: 78, y: legendY + 10))
    ctx.addLine(to: CGPoint(x: 100, y: legendY + 10))
    ctx.strokePath()
    drawText(ctx, "压缩前", at: CGPoint(x: 106, y: legendY), size: 11.5, color: ink, weight: .medium)

    ctx.setStrokeColor(curveColor.cgColor)
    ctx.setLineWidth(2.4)
    ctx.move(to: CGPoint(x: 178, y: legendY + 4))
    ctx.addLine(to: CGPoint(x: 200, y: legendY + 4))
    ctx.strokePath()
    drawText(ctx, "压缩后", at: CGPoint(x: 206, y: legendY), size: 11.5, color: ink, weight: .medium)

    let makeup = report?.makeupDB ?? 0
    let maxRed = report?.maxReductionDB ?? 0
    footerBox(ctx, width: width, lines: [
        String(format: "这段素材上：自动补偿 +%.1f dB，最大压 %.1f dB。补偿量取「有压缩的帧」的中位数", makeup, maxRed),
        "补偿对安静段也生效——这是补偿增益的定义，不是只补被压的地方。想整体更响就交给响度标准化，两件事各管一头",
        "启动 8 ms 让字头不漏，释放 120 ms 让音节之间不会「一压一放」地抽搐"
    ])

    save(ctx, "\(dir)/envelope.png")
}

// ═══════════════════════════════════════════════════
// 图 3：设置面板
// ═══════════════════════════════════════════════════

func render(_ rootView: some View, size: NSSize, path: String, title: String, settle: Double = 1.8) {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 40, width: size.width, height: size.height),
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
        settings.compressor.enabled = true
        settings.compressor.thresholdDB = -20
        settings.compressor.ratio = 4
    }

    print("压缩 enabled = \(state.currentProject.settings.compressor.enabled)")
    render(HStack(spacing: 0) {
        SettingsView(initialTab: 2).environmentObject(state)
        Color.clear.frame(width: 12)
    }, size: NSSize(width: 660, height: 1020), path: "\(dir)/panel.png", title: "设置 · 导出")

    exit(0)
}
