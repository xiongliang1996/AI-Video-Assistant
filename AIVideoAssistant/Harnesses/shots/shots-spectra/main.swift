//
//  噪声谱对比：真噪声 / 自动分位估计 / 手动区间均值
//

import Foundation
import AppKit
import CoreText
import AVFoundation

let dir = "/tmp/aiva-pip/shots-noisepick"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

let rate = 48000
let ch = 2
let seconds = 6
let frames = rate * seconds
let cleanFrames = rate / 2      // 前 0.5 秒是纯噪声

struct LCG {
    var state: UInt64
    mutating func next01() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func uniform(_ a: Double) -> Double { (next01() * 2 - 1) * a }
}

var rng = LCG(state: 0xBEEF)
var pure = [Float](repeating: 0, count: frames * ch)
var mixed = [Float](repeating: 0, count: frames * ch)
for i in 0..<frames {
    let v = Float(rng.uniform(0.02))
    pure[i * ch] = v; pure[i * ch + 1] = v
    let t = Double(i) / Double(rate)
    // 只有前 0.5 秒干净，之后一直有人声（三个谐波）
    var voice: Float = 0
    if t >= 0.5 {
        voice = Float(0.13 * sin(2 * .pi * 180 * t)
                      + 0.07 * sin(2 * .pi * 360 * t)
                      + 0.035 * sin(2 * .pi * 720 * t))
    }
    mixed[i * ch] = v + voice
    mixed[i * ch + 1] = v + voice
}

guard let truth = SpectralDenoiser.estimateNoiseInRange(pure, channels: ch, frames: frames,
                                                        range: 0..<cleanFrames),
      let manual = SpectralDenoiser.estimateNoiseInRange(mixed, channels: ch, frames: frames,
                                                         range: 0..<cleanFrames) else {
    print("估不出噪声谱")
    exit(1)
}
let auto = SpectralDenoiser.estimateNoise(mixed, channels: ch, frames: frames)

let bins = truth.power.count
let maxHz = 1000.0
let maxBin = min(bins - 1, Int(maxHz / (48000.0 / Double(SpectralDenoiser.fftSize))))

func dbSeries(_ power: [Float]) -> [Double] {
    (0...maxBin).map { k in
        let p = Double(power[k])
        return p > 0 ? 10 * log10(p) : -80
    }
}

let truthDB = dbSeries(truth.power)
let manualDB = dbSeries(manual.power)
let autoDB = dbSeries(auto.power)

print(String(format: "真噪声谱中位数 %.1f dB · 自动 %.1f · 手动 %.1f",
             10 * log10(Double(truth.power.sorted()[bins / 2])),
             10 * log10(Double(auto.power.sorted()[bins / 2])),
             10 * log10(Double(manual.power.sorted()[bins / 2]))))

// ── 画图 ──

let width: CGFloat = 980
let height: CGFloat = 620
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

drawText("噪声谱：自动分位估计 vs 手动框选区间", at: CGPoint(x: 34, y: height - 44),
         size: 16, color: ink, weight: .semibold)
drawText("素材：6 秒口播，只有前 0.5 秒是纯底噪，之后一直有人声（180 / 360 / 720 Hz）",
         at: CGPoint(x: 34, y: height - 64), size: 11.5, color: muted)

// 绘图区
let plot = CGRect(x: 66, y: 160, width: width - 110, height: 330)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: plot, cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()

let minDB = -24.0
let maxDB = 14.0
func point(bin k: Int, db: Double) -> CGPoint {
    let x = plot.minX + plot.width * CGFloat(Double(k) / Double(maxBin))
    let y = plot.minY + plot.height * CGFloat((db - minDB) / (maxDB - minDB))
    return CGPoint(x: x, y: y)
}

// 网格
ctx.setStrokeColor(CGColor(red: 0.90, green: 0.91, blue: 0.93, alpha: 1))
ctx.setLineWidth(1)
for db in stride(from: -20.0, through: 10.0, by: 10.0) {
    let y = plot.minY + plot.height * CGFloat((db - minDB) / (maxDB - minDB))
    ctx.move(to: CGPoint(x: plot.minX, y: y))
    ctx.addLine(to: CGPoint(x: plot.maxX, y: y))
    ctx.strokePath()
    drawText(String(format: "%+.0f dB", db),
             at: CGPoint(x: 22, y: y - 5), size: 10, color: muted)
}
for hz in stride(from: 0.0, through: 1000.0, by: 250.0) {
    let x = plot.minX + plot.width * CGFloat(hz / maxHz)
    ctx.move(to: CGPoint(x: x, y: plot.minY))
    ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
    ctx.strokePath()
    drawText(String(format: "%.0f Hz", hz),
             at: CGPoint(x: x - 16, y: plot.minY - 18), size: 10, color: muted)
}

func stroke(_ series: [Double], color: NSColor, lineWidth: CGFloat, dashed: Bool = false) {
    ctx.setStrokeColor(color.cgColor)
    ctx.setLineWidth(lineWidth)
    ctx.setLineJoin(.round)
    ctx.setLineDash(phase: 0, lengths: dashed ? [5, 4] : [])
    var started = false
    for (k, db) in series.enumerated() {
        let p = point(bin: k, db: db)
        if started { ctx.addLine(to: p) } else { ctx.move(to: p); started = true }
    }
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
}

let autoColor = NSColor(calibratedRed: 0.92, green: 0.42, blue: 0.32, alpha: 1)
let manualColor = NSColor(calibratedRed: 0.16, green: 0.55, blue: 0.86, alpha: 1)
let truthColor = NSColor(calibratedRed: 0.55, green: 0.58, blue: 0.65, alpha: 1)

stroke(autoDB, color: autoColor, lineWidth: 1.6)
stroke(manualDB, color: manualColor, lineWidth: 2.2)
stroke(truthDB, color: truthColor, lineWidth: 1.8, dashed: true)

// 人声谐波位置标注
for (hz, label) in [(180.0, "180"), (360.0, "360"), (720.0, "720")] {
    let x = plot.minX + plot.width * CGFloat(hz / maxHz)
    ctx.setStrokeColor(CGColor(red: 0.92, green: 0.42, blue: 0.32, alpha: 0.25))
    ctx.setLineWidth(1)
    ctx.setLineDash(phase: 0, lengths: [3, 3])
    ctx.move(to: CGPoint(x: x, y: plot.minY))
    ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    drawText("\(label) Hz", at: CGPoint(x: x + 3, y: plot.maxY - 14),
             size: 9, color: autoColor)
}

// 图例
let legendY = plot.maxY + 34
func legendItem(x: CGFloat, color: NSColor, title: String, detail: String) {
    ctx.setStrokeColor(color.cgColor)
    ctx.setLineWidth(2.4)
    ctx.move(to: CGPoint(x: x, y: legendY + 6))
    ctx.addLine(to: CGPoint(x: x + 22, y: legendY + 6))
    ctx.strokePath()
    drawText(title, at: CGPoint(x: x + 30, y: legendY), size: 11.5, color: ink, weight: .medium)
    drawText(detail, at: CGPoint(x: x + 30, y: legendY - 15), size: 10, color: muted)
}
legendItem(x: 68, color: truthColor, title: "真实噪声谱（虚线）", detail: "纯噪声段单独算出来的参考")
legendItem(x: 330, color: autoColor, title: "自动估计（20% 分位）", detail: "落在人声帧上，谐波处凸起 20 dB")
legendItem(x: 620, color: manualColor, title: "手动框选（区间均值）", detail: "与真值逐频点重合")

// 结论条
let footer = CGRect(x: 34, y: 20, width: width - 68, height: 44)
ctx.setFillColor(CGColor(red: 0.92, green: 0.96, blue: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: footer, cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()
drawText("自动估计把 180 / 360 / 720 Hz 的人声谐波当成噪声写进了噪声谱，降噪于是从这几个频点下手削人声；手动框选那段没有这个偏差",
         at: CGPoint(x: footer.minX + 14, y: footer.midY - 6),
         size: 11, color: NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.7, alpha: 1))

if let png = ctx.makeImage(),
   let data = NSBitmapImageRep(cgImage: png).representation(using: .png, properties: [:]) {
    try? data.write(to: URL(fileURLWithPath: "\(dir)/spectra.png"))
    print("📸 \(dir)/spectra.png \(Int(width * scale))x\(Int(height * scale))")
}

exit(0)
