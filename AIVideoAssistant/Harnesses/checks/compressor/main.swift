import Foundation
import AVFoundation
import AppKit

var passed = 0
var failed = 0

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    if ok { passed += 1; print("  ✅ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
    else { failed += 1; print("  ❌ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
}

func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }
func db(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -.infinity }

let rate = 48000.0

func sine(amp: Double, hz: Double, seconds: Double, channels: Int = 1) -> [Float] {
    let frames = Int((rate * seconds).rounded())
    var out = [Float](repeating: 0, count: frames * channels)
    for i in 0..<frames {
        let v = Float(amp * sin(2 * .pi * hz * Double(i) / rate))
        for c in 0..<channels { out[i * channels + c] = v }
    }
    return out
}

/// 秒区间上的 RMS（只取第一个通道，测试都是左右同相）
func rms(_ s: [Float], channels: Int, from: Double, to: Double) -> Double {
    let frames = s.count / channels
    let a = max(0, min(frames, Int((from * rate).rounded())))
    let b = max(a, min(frames, Int((to * rate).rounded())))
    guard b > a else { return 0 }
    var sum = 0.0
    for i in a..<b {
        let v = Double(s[i * channels])
        sum += v * v
    }
    return sqrt(sum / Double(b - a))
}

func peak(_ s: [Float]) -> Double {
    var p = 0.0
    for v in s { p = max(p, abs(Double(v))) }
    return p
}

func settings(threshold: Double, ratio: Double) -> CompressorSettings {
    var s = CompressorSettings()
    s.enabled = true
    s.thresholdDB = threshold
    s.ratio = ratio
    return s
}

print("=== 1. 静态曲线 ===")
do {
    let slope = 1 - 1 / 4.0
    // 门限下 10 dB：完全不压
    check(Compressor.gainReduction(levelDB: -30, threshold: -20, slope: slope, knee: 6) == 0,
          "门限下 10 dB 不压")
    // 门限 +10 dB：硬折段 = 10 × 0.75
    let hard = Compressor.gainReduction(levelDB: -10, threshold: -20, slope: slope, knee: 6)
    check(near(hard, -7.5, 0.001), "门限上 10 dB 压 7.5 dB",
          String(format: "%.3f dB", hard))
    // 膝顶（门限 +3 dB）处，二次段与硬折段必须接上
    let atKnee = Compressor.gainReduction(levelDB: -17, threshold: -20, slope: slope, knee: 6)
    check(near(atKnee, -2.25, 0.001), "膝顶 = 3 × 0.75",
          String(format: "%.3f dB", atKnee))
    // 膝中点：x = 3，−(0.75 × 9) / 12
    let atMiddle = Compressor.gainReduction(levelDB: -20, threshold: -20, slope: slope, knee: 6)
    check(near(atMiddle, -0.5625, 0.001), "膝中点 = −0.5625 dB",
          String(format: "%.4f dB", atMiddle))
    // 连续性：膝顶左右各偏 1e-4 dB
    let below = Compressor.gainReduction(levelDB: -17.0001, threshold: -20, slope: slope, knee: 6)
    let above = Compressor.gainReduction(levelDB: -16.9999, threshold: -20, slope: slope, knee: 6)
    check(abs(below - above) < 0.002, "膝顶处连续",
          String(format: "%.5f vs %.5f", below, above))
    // 斜率连续：数值微分
    let d1 = Compressor.gainReduction(levelDB: -17.1, threshold: -20, slope: slope, knee: 6)
        - Compressor.gainReduction(levelDB: -17.2, threshold: -20, slope: slope, knee: 6)
    let d2 = Compressor.gainReduction(levelDB: -16.9, threshold: -20, slope: slope, knee: 6)
        - Compressor.gainReduction(levelDB: -17.0, threshold: -20, slope: slope, knee: 6)
    check(abs(d1 - d2) < 0.002, "膝顶处斜率连续",
          String(format: "%.4f vs %.4f", d1, d2))
    // 膝底（门限 −3 dB）增益为 0
    let atFloor = Compressor.gainReduction(levelDB: -23, threshold: -20, slope: slope, knee: 6)
    check(abs(atFloor) < 0.001, "膝底增益为 0")
}

print("\n=== 2. 稳态正弦：补偿把电平还原 ===")
do {
    let input = sine(amp: 0.3162, hz: 1000, seconds: 1.0)   // −10 dBFS 峰值
    var out = input
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -20, ratio: 4),
                                    sampleRate: rate)
    guard let report else { check(false, "报告不为 nil"); exit(1) }

    check(near(report.maxReductionDB, 7.5, 0.2), "最大压缩量 = 7.5 dB",
          String(format: "%.2f dB", report.maxReductionDB))
    check(near(report.makeupDB, 7.5, 0.2), "自动补偿 = 7.5 dB",
          String(format: "%.2f dB", report.makeupDB))

    let before = rms(input, channels: 1, from: 0.3, to: 0.9)
    let after = rms(out, channels: 1, from: 0.3, to: 0.9)
    check(near(db(after / before), 0, 0.15), "稳态电平回到原样",
          String(format: "%+.3f dB", db(after / before)))
    check(report.limitedSamples == 0, "没有触发限幅")
}

print("\n=== 3. 比率 1.5 ===")
do {
    var out = sine(amp: 0.3162, hz: 1000, seconds: 1.0)
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -20, ratio: 1.5),
                                    sampleRate: rate)
    // (1 − 1/1.5) × 10 = 3.333
    check(report.map { near($0.maxReductionDB, 3.333, 0.2) } ?? false,
          "1.5:1 压 3.3 dB",
          String(format: "%.2f dB", report?.maxReductionDB ?? -1))
}

print("\n=== 4. 门限以下完全不动 ===")
do {
    let input = sine(amp: 0.0316, hz: 1000, seconds: 1.0)   // −30 dBFS
    var out = input
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -20, ratio: 4),
                                    sampleRate: rate)
    check(report != nil && report!.triggered == false, "报告存在但标记未触发")
    var identical = true
    for i in 0..<input.count where input[i] != out[i] { identical = false; break }
    check(identical, "采样逐位未变")
    check(report?.summary.contains("没有超过门限") ?? false, "摘要说明未触发")
}

print("\n=== 5. 两段电平：动态范围被压小 ===")
do {
    // 前 1 秒 −6 dBFS，后 1 秒 −30 dBFS
    var input = [Float](repeating: 0, count: Int(rate * 2))
    let loud = sine(amp: 0.5, hz: 1000, seconds: 1.0)
    let quiet = sine(amp: 0.0316, hz: 1000, seconds: 1.0)
    for i in 0..<Int(rate) { input[i] = loud[i]; input[Int(rate) + i] = quiet[i] }

    var out = input
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -20, ratio: 4),
                                    sampleRate: rate)
    guard let report else { check(false, "报告不为 nil"); exit(1) }

    // 补偿按「有压缩的帧上的中位数」算，落在响的那段上
    check(near(report.makeupDB, 10.5, 0.4), "补偿取响段的压缩量",
          String(format: "%.2f dB", report.makeupDB))

    let loudBefore = db(rms(input, channels: 1, from: 0.6, to: 0.95))
    let quietBefore = db(rms(input, channels: 1, from: 1.6, to: 1.95))
    let loudAfter = db(rms(out, channels: 1, from: 0.6, to: 0.95))
    let quietAfter = db(rms(out, channels: 1, from: 1.6, to: 1.95))

    let rangeBefore = loudBefore - quietBefore
    let rangeAfter = loudAfter - quietAfter
    // 0.5 与 0.0316 的峰值差 24 dB（RMS 也是 24 dB，正弦的波峰因数一样）
    check(near(rangeBefore, 24, 0.5), "原始动态 24 dB",
          String(format: "%.1f dB", rangeBefore))
    check(rangeAfter < rangeBefore - 8 && rangeAfter > rangeBefore - 13,
          "动态范围压到 11–16 dB",
          String(format: "%.1f dB", rangeAfter))
    check(near(loudAfter, loudBefore, 0.3), "响的那段回到原电平",
          String(format: "%+.2f dB", loudAfter - loudBefore))
    check(quietAfter > quietBefore + 8, "安静那段被抬上来",
          String(format: "%+.1f dB", quietAfter - quietBefore))
}

print("\n=== 6. 立体声联动 ===")
do {
    let frames = Int(rate)
    var input = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        let t = Double(i) / rate
        input[i * 2] = Float(0.3162 * sin(2 * .pi * 1000 * t))       // 左 −10 dBFS
        input[i * 2 + 1] = Float(0.0316 * sin(2 * .pi * 1000 * t))   // 右 −30 dBFS
    }
    var out = input
    _ = Compressor.process(&out, channels: 2,
                           settings: settings(threshold: -20, ratio: 4),
                           sampleRate: rate)

    func channelRMS(_ s: [Float], _ c: Int) -> Double {
        var sum = 0.0
        let a = Int(rate * 0.3), b = Int(rate * 0.9)
        for i in a..<b { let v = Double(s[i * 2 + c]); sum += v * v }
        return sqrt(sum / Double(b - a))
    }
    let before = db(channelRMS(input, 0) / channelRMS(input, 1))
    let after = db(channelRMS(out, 0) / channelRMS(out, 1))
    check(near(before, after, 0.05), "左右比例不变（同一条增益）",
          String(format: "%.2f → %.2f dB", before, after))
    // 两条通道拿到的是同一条增益：各自的电平变化必须一致
    let leftChange = db(channelRMS(out, 0) / channelRMS(input, 0))
    let rightChange = db(channelRMS(out, 1) / channelRMS(input, 1))
    check(near(leftChange, rightChange, 0.02), "两声道电平变化完全相同",
          String(format: "左 %+.2f / 右 %+.2f dB", leftChange, rightChange))
}

print("\n=== 7. 启动时间常数 ===")
do {
    // 直流阶跃：包络 8 ms 到 63%，dB 上只走 4 dB，所以压缩量到不了稳态的 63%
    let frames = Int(rate * 0.5)
    var out = [Float](repeating: 0.2, count: frames)
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -20, ratio: 4),
                                    sampleRate: rate)
    guard let report else { check(false, "报告不为 nil"); exit(1) }
    let steady = 20 * log10(0.2) - (-20)   // 6 dB over
    let steadyReduction = steady * 0.75    // 4.5 dB

    func reductionAt(ms: Double) -> Double {
        let i = Int(ms / 1000 * rate)
        let g = db(Double(out[i]) / 0.2)
        return -(g - report.makeupDB)   // 减掉补偿，剩下的是压缩量
    }
    let at2 = reductionAt(ms: 2)
    let at8 = reductionAt(ms: 8)
    let at24 = reductionAt(ms: 24)
    check(at2 < at8 && at8 < at24, "压缩量单调逼近稳态",
          String(format: "2ms %.2f / 8ms %.2f / 24ms %.2f dB", at2, at8, at24))
    // 8 ms 时间常数：一阶系统在 τ 处走到 63%
    check(at8 > steadyReduction * 0.52 && at8 < steadyReduction * 0.75,
          "8 ms 处走到稳态的六成左右",
          String(format: "%.2f / %.2f dB", at8, steadyReduction))
    check(near(at24, steadyReduction, 0.35), "24 ms 已基本到位",
          String(format: "%.2f / %.2f dB", at24, steadyReduction))
}

print("\n=== 8. 释放时间常数 ===")
do {
    // 前 0.5 秒 −14 dBFS，之后 −22 dBFS。两段都在门限上，释放过程中增益应介于两者之间
    let frames = Int(rate * 1.5)
    var input = [Float](repeating: 0, count: frames)
    for i in 0..<frames {
        let t = Double(i) / rate
        let amp = t < 0.5 ? 0.2 : 0.0794
        input[i] = Float(amp * sin(2 * .pi * 1000 * t))
    }
    var out = input
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -20, ratio: 4),
                                    sampleRate: rate)
    guard let report else { check(false, "报告不为 nil"); exit(1) }

    func levelAt(_ seconds: Double) -> Double {
        let a = Int((seconds - 0.05) * rate), b = Int(seconds * rate)
        var sum = 0.0
        for i in a..<b { let v = Double(out[i]); sum += v * v }
        return db(sqrt(sum / Double(b - a)))
    }
    // 两段的压缩量直接按静态曲线算：−14 dBFS 在硬折段压 4.5 dB，
    // −22 dBFS 落在软膝里只压 0.06 dB（膝底是门限 −3 dB）
    let makeup = report.makeupDB
    let grLoud = Compressor.gainReduction(levelDB: -14, threshold: -20, slope: 0.75, knee: 6)
    let grQuiet = Compressor.gainReduction(levelDB: -22, threshold: -20, slope: 0.75, knee: 6)
    let steadyLoud = db(rms(input, channels: 1, from: 0.4, to: 0.49)) + makeup + grLoud
    let steadyQuiet = db(rms(input, channels: 1, from: 1.35, to: 1.49)) + makeup + grQuiet

    check(near(levelAt(0.45), steadyLoud, 0.3), "释放前停在响段的稳态电平",
          String(format: "%.2f / 预期 %.2f", levelAt(0.45), steadyLoud))
    // 释放过程中还在多压，电平会先偏低，再慢慢回到安静段的稳态
    let mid = levelAt(0.56)
    check(mid < steadyQuiet - 0.5, "释放途中压得比稳态更狠",
          String(format: "60ms %.2f / 稳态 %.2f dB", mid, steadyQuiet))
    check(near(levelAt(1.4), steadyQuiet, 0.3), "释放结束后落到安静段稳态",
          String(format: "%.2f / 预期 %.2f", levelAt(1.4), steadyQuiet))
}

print("\n=== 9. 大补偿也不削波 ===")
do {
    var out = sine(amp: 0.99, hz: 1000, seconds: 0.6)
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -30, ratio: 8),
                                    sampleRate: rate)
    guard let report else { check(false, "报告不为 nil"); exit(1) }
    let ceiling = pow(10, Compressor.ceilingDB / 20)
    check(peak(out) <= ceiling + 1e-5, "峰值不超过 −1 dBFS",
          String(format: "%.4f（上限 %.4f）", peak(out), ceiling))
    check(report.limitedSamples > 0, "报告记录了被限幅的样本",
          "\(report.limitedSamples) 个")
    check(report.maxReductionDB > 20, "压缩量确实很大",
          String(format: "%.1f dB", report.maxReductionDB))
}

print("\n=== 10. 边界 ===")
do {
    var empty: [Float] = []
    check(Compressor.process(&empty, channels: 2,
                             settings: settings(threshold: -20, ratio: 4),
                             sampleRate: rate) == nil, "空数组返回 nil")

    var silent = [Float](repeating: 0, count: 48000)
    let r = Compressor.process(&silent, channels: 1,
                               settings: settings(threshold: -20, ratio: 4),
                               sampleRate: rate)
    check(r != nil && r!.triggered == false, "全零不触发")
    check(silent.allSatisfy { $0 == 0 }, "全零没被写脏")
    check(!silent.contains { $0.isNaN }, "没有 NaN")

    var off = sine(amp: 0.5, hz: 1000, seconds: 0.2)
    var s = CompressorSettings()
    s.enabled = false
    check(Compressor.process(&off, channels: 1, settings: s, sampleRate: rate) == nil,
          "关闭时返回 nil")

    s.enabled = true
    s.ratio = 1.0
    check(Compressor.process(&off, channels: 1, settings: s, sampleRate: rate) == nil,
          "比率 1.0 视同关闭")

    // 单声道 / 44.1k 也要给出同样的压缩量
    let frames = Int(44100 * 1.0)
    var mono = [Float](repeating: 0, count: frames)
    for i in 0..<frames {
        mono[i] = Float(0.3162 * sin(2 * .pi * 1000 * Double(i) / 44100))
    }
    let r44 = Compressor.process(&mono, channels: 1,
                                 settings: settings(threshold: -20, ratio: 4),
                                 sampleRate: 44100)
    check(r44.map { near($0.maxReductionDB, 7.5, 0.3) } ?? false,
          "44.1k 下压缩量一致",
          String(format: "%.2f dB", r44?.maxReductionDB ?? -1))
}

print("\n=== 11. 文案与 Codable ===")
do {
    let s = settings(threshold: -18, ratio: 3)
    check(s.summary == "门限 −18 dBFS · 3.0:1", "设置摘要", s.summary)
    check(CompressorSettings.signed(-18, decimals: 0) == "−18", "负数用 U+2212")
    check(CompressorSettings.signed(2.5) == "+2.5", "正数带加号")

    var out = sine(amp: 0.3162, hz: 1000, seconds: 0.5)
    let report = Compressor.process(&out, channels: 1,
                                    settings: settings(threshold: -20, ratio: 4),
                                    sampleRate: rate)!
    check(report.summary.contains("最大压 7.5 dB"), "报告摘要含压缩量", report.summary)
    check(report.summary.contains("补偿 +7.5 dB"), "报告摘要含补偿量")

    // 老项目文件没有 compressor 字段，要解出默认值（关闭）
    let legacy = """
    {"resolution":"1080p","fps":30,"format":"mp4","quality":"高","fillMode":"fit",
     "loudness":"off","denoise":"off"}
    """
    let data = legacy.data(using: .utf8)!
    if let decoded = try? JSONDecoder().decode(ExportSettings.self, from: data) {
        check(decoded.compressor.enabled == false, "老项目缺字段解出「关闭」")
        check(decoded.compressor.thresholdDB == -18, "门限默认 −18")
    } else {
        check(false, "老项目文件能解码")
    }

    // 往返
    var round = ExportSettings()
    round.compressor = settings(threshold: -24, ratio: 5.5)
    if let encoded = try? JSONEncoder().encode(round),
       let decoded = try? JSONDecoder().decode(ExportSettings.self, from: encoded) {
        check(decoded.compressor.thresholdDB == -24 && decoded.compressor.ratio == 5.5,
              "编解码往返保持参数")
    } else {
        check(false, "编解码往返")
    }
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
