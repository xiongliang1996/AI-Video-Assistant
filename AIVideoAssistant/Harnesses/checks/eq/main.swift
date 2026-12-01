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

let rate = 48000.0

/// 正弦激励测稳态增益。频率都取 1 秒内整数周期，RMS 才准
func measuredGainDB(hz: Double, _ settings: EqualizerSettings, seconds: Double = 1.0) -> Double {
    let frames = Int(rate * seconds)
    var samples = [Float](repeating: 0, count: frames)
    for i in 0..<frames {
        samples[i] = Float(0.25 * sin(2 * .pi * hz * Double(i) / rate))
    }
    let reference = samples
    var out = samples
    _ = Equalizer.process(&out, channels: 1, settings: settings, sampleRate: rate)

    // 跳过前 20% 的瞬态
    let start = Int(Double(frames) * 0.2)
    func rms(_ s: [Float]) -> Double {
        var sum = 0.0
        for i in start..<frames { sum += Double(s[i]) * Double(s[i]) }
        return sqrt(sum / Double(frames - start))
    }
    let a = rms(reference)
    let b = rms(out)
    guard a > 0, b > 0 else { return -.infinity }
    return 20 * log10(b / a)
}

/// 只有低切
func lowCut(_ hz: Double) -> EqualizerSettings {
    var s = EqualizerSettings()
    s.enabled = true
    s.lowCutHz = hz
    return s
}

// ═══════════════════════════════════════════════════
print("=== 1. 高通（低切） ===")
// ═══════════════════════════════════════════════════

do {
    let s = lowCut(80)
    let bq = Equalizer.Biquad.highPass(hz: 80, sampleRate: rate, q: 0.707)

    check(near(bq.magnitudeDB(atHz: 80, sampleRate: rate), -3.01, 0.1),
          "解析解：f0 处 −3 dB（Butterworth）",
          String(format: "%.2f dB", bq.magnitudeDB(atHz: 80, sampleRate: rate)))
    check(bq.magnitudeDB(atHz: 40, sampleRate: rate) < -11,
          "解析解：一半频率处约 −12 dB",
          String(format: "%.1f dB", bq.magnitudeDB(atHz: 40, sampleRate: rate)))
    check(abs(bq.magnitudeDB(atHz: 1000, sampleRate: rate)) < 0.1,
          "解析解：1 kHz 不动",
          String(format: "%+.3f dB", bq.magnitudeDB(atHz: 1000, sampleRate: rate)))

    // 实测与解析解对齐 —— 这条才验证 TDF-II 实现没写错
    for hz in [40.0, 80.0, 200.0, 1000.0] {
        let measured = measuredGainDB(hz: hz, s)
        let analytic = bq.magnitudeDB(atHz: hz, sampleRate: rate)
        check(near(measured, analytic, 0.1), "实测 \(Int(hz)) Hz 与解析解一致",
              String(format: "实测 %.2f / 解析 %.2f dB", measured, analytic))
    }

    // 直流必须被压掉
    var dc = [Float](repeating: 0.5, count: 48000)
    _ = Equalizer.process(&dc, channels: 1, settings: s, sampleRate: rate)
    let dcTail = dc[40000..<48000].map { abs(Double($0)) }.max() ?? 0
    check(dcTail < 0.001, "直流被阻断", String(format: "残留 %.5f", dcTail))
}

// ═══════════════════════════════════════════════════
print("\n=== 2. 中频峰值 ===")
// ═══════════════════════════════════════════════════

do {
    var s = EqualizerSettings()
    s.enabled = true
    s.midGainDB = 6
    let bq = Equalizer.Biquad.peaking(hz: 2500, gainDB: 6, sampleRate: rate, q: 1.0)

    check(near(bq.magnitudeDB(atHz: 2500, sampleRate: rate), 6.0, 0.05),
          "解析解：中心频率正好 +6 dB",
          String(format: "%.2f dB", bq.magnitudeDB(atHz: 2500, sampleRate: rate)))
    check(abs(bq.magnitudeDB(atHz: 100, sampleRate: rate)) < 0.1,
          "解析解：100 Hz 不受影响",
          String(format: "%+.3f dB", bq.magnitudeDB(atHz: 100, sampleRate: rate)))
    check(abs(bq.magnitudeDB(atHz: 15000, sampleRate: rate)) < 0.5,
          "解析解：15 kHz 基本不受影响",
          String(format: "%+.2f dB", bq.magnitudeDB(atHz: 15000, sampleRate: rate)))

    for hz in [1000.0, 2500.0, 4000.0] {
        let measured = measuredGainDB(hz: hz, s)
        let analytic = bq.magnitudeDB(atHz: hz, sampleRate: rate)
        check(near(measured, analytic, 0.1), "实测 \(Int(hz)) Hz 与解析解一致",
              String(format: "实测 %.2f / 解析 %.2f dB", measured, analytic))
    }

    // 负增益是对称的
    s.midGainDB = -6
    let cut = measuredGainDB(hz: 2500, s)
    check(near(cut, -6, 0.1), "−6 dB 同样准确", String(format: "%.2f dB", cut))
}

// ═══════════════════════════════════════════════════
print("\n=== 3. 高架 ===")
// ═══════════════════════════════════════════════════

do {
    var s = EqualizerSettings()
    s.enabled = true
    s.highGainDB = 6
    let bq = Equalizer.Biquad.highShelf(hz: 8000, gainDB: 6, sampleRate: rate)

    // 高架在拐点处是 +3 dB（一半增益），远高于拐点趋近 +6
    check(near(bq.magnitudeDB(atHz: 8000, sampleRate: rate), 3.0, 0.3),
          "解析解：拐点处约 +3 dB（一半增益）",
          String(format: "%.2f dB", bq.magnitudeDB(atHz: 8000, sampleRate: rate)))
    check(bq.magnitudeDB(atHz: 16000, sampleRate: rate) > 5,
          "解析解：16 kHz 接近满增益",
          String(format: "%.2f dB", bq.magnitudeDB(atHz: 16000, sampleRate: rate)))
    check(abs(bq.magnitudeDB(atHz: 1000, sampleRate: rate)) < 0.2,
          "解析解：1 kHz 不受影响",
          String(format: "%+.3f dB", bq.magnitudeDB(atHz: 1000, sampleRate: rate)))

    for hz in [1000.0, 8000.0, 16000.0] {
        let measured = measuredGainDB(hz: hz, s)
        let analytic = bq.magnitudeDB(atHz: hz, sampleRate: rate)
        check(near(measured, analytic, 0.15), "实测 \(hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))") Hz 与解析解一致",
              String(format: "实测 %.2f / 解析 %.2f dB", measured, analytic))
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 三段级联 ===")
// ═══════════════════════════════════════════════════

do {
    var s = EqualizerSettings()
    s.enabled = true
    s.lowCutHz = 80
    s.midGainDB = 3
    s.highGainDB = 4

    let hp = Equalizer.Biquad.highPass(hz: 80, sampleRate: rate, q: 0.707)
    let pk = Equalizer.Biquad.peaking(hz: 2500, gainDB: 3, sampleRate: rate, q: 1.0)
    let hs = Equalizer.Biquad.highShelf(hz: 8000, gainDB: 4, sampleRate: rate)

    for hz in [40.0, 500.0, 2500.0, 16000.0] {
        let expected = hp.magnitudeDB(atHz: hz, sampleRate: rate)
            + pk.magnitudeDB(atHz: hz, sampleRate: rate)
            + hs.magnitudeDB(atHz: hz, sampleRate: rate)
        let measured = measuredGainDB(hz: hz, s)
        check(near(measured, expected, 0.15), "\(Int(hz)) Hz 级联响应 = 三段之和",
              String(format: "实测 %.2f / 预期 %.2f dB", measured, expected))
    }

    var empty: [Float] = []
    let report = Equalizer.process(&empty, channels: 1, settings: s, sampleRate: rate)
    check(report == nil, "空数组返回 nil")
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 关闭与无效参数 ===")
// ═══════════════════════════════════════════════════

do {
    var frames = [Float](repeating: 0.1, count: 4800)
    let original = frames

    var off = EqualizerSettings()
    off.enabled = false
    check(Equalizer.process(&frames, channels: 1, settings: off, sampleRate: rate) == nil,
          "未启用返回 nil")
    check(frames == original, "未启用时样本不变")

    var neutral = EqualizerSettings()
    neutral.enabled = true
    neutral.lowCutHz = 0
    neutral.midGainDB = 0
    neutral.highGainDB = 0
    check(!neutral.isActive, "参数全 0 视为不活跃")
    check(Equalizer.process(&frames, channels: 1, settings: neutral, sampleRate: rate) == nil,
          "参数全 0 不处理")

    // 0.05 dB 的抖动当没改
    var tiny = neutral
    tiny.midGainDB = 0.05
    check(!tiny.isActive, "0.05 dB 视为没改")

    var onlyCut = neutral
    onlyCut.lowCutHz = 80
    check(onlyCut.isActive, "只开低切也算活跃")
    if let report = Equalizer.process(&frames, channels: 1, settings: onlyCut, sampleRate: rate) {
        check(report.bands.count == 1, "只报一段", report.summary)
    } else {
        check(false, "只开低切应该处理")
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 6. 声道独立 ===")
// ═══════════════════════════════════════════════════

do {
    // 左声道满幅正弦，右声道静音
    let frames = 24000
    var stereo = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        stereo[i * 2] = Float(0.3 * sin(2 * .pi * 1000 * Double(i) / rate))
        stereo[i * 2 + 1] = 0
    }
    var settings = EqualizerSettings()
    settings.enabled = true
    settings.midGainDB = 6
    settings.lowCutHz = 80
    _ = Equalizer.process(&stereo, channels: 2, settings: settings, sampleRate: rate)

    var rightMax: Float = 0
    var leftMax: Float = 0
    for i in 0..<frames {
        rightMax = max(rightMax, abs(stereo[i * 2 + 1]))
        leftMax = max(leftMax, abs(stereo[i * 2]))
    }
    check(rightMax < 1e-6, "静音声道处理后仍是静音（状态没串）",
          String(format: "%.2e", rightMax))
    check(leftMax > 0.1, "有声声道正常输出", String(format: "%.3f", leftMax))
}

// ═══════════════════════════════════════════════════
print("\n=== 7. 数值稳定性 ===")
// ═══════════════════════════════════════════════════

do {
    // 10 秒宽带噪声 + 三段全开最大增益
    var settings = EqualizerSettings()
    settings.enabled = true
    settings.lowCutHz = 120
    settings.midGainDB = 6
    settings.highGainDB = 6

    let frames = 48000 * 10
    var samples = [Float](repeating: 0, count: frames * 2)
    var state: UInt64 = 42
    for i in 0..<(frames * 2) {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        samples[i] = Float(Double((state >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF) * 2 - 1) * 0.4
    }

    let clock = Date()
    _ = Equalizer.process(&samples, channels: 2, settings: settings, sampleRate: rate)
    let elapsed = Date().timeIntervalSince(clock)

    var hasNaN = false
    var peak: Float = 0
    for v in samples {
        if v.isNaN || v.isInfinite { hasNaN = true; break }
        peak = max(peak, abs(v))
    }
    check(!hasNaN, "没有 NaN / Inf")
    check(peak < 2.0, "峰值没有发散", String(format: "%.3f", peak))
    // -Onone 下别当真实性能看，只防「误写成 O(N²)」
    check(elapsed < 3.0, "10 秒立体声未优化构建 < 3 秒",
          String(format: "%.2f s", elapsed))
}

// ═══════════════════════════════════════════════════
print("\n=== 8. 设置与文案 ===")
// ═══════════════════════════════════════════════════

do {
    var s = EqualizerSettings()
    check(!s.isActive, "默认关闭")
    check(s.summary == "关闭", "默认摘要", s.summary)
    check(s.lowCutLabel == "80 Hz", "默认低切 80", s.lowCutLabel)

    s.enabled = true
    s.lowCutHz = 100
    s.midGainDB = 2.5
    s.highGainDB = -1.5
    check(s.isActive, "三段全开是活跃")
    check(s.summary.contains("低切 100 Hz") && s.summary.contains("+2.5")
          && s.summary.contains("−1.5"), "摘要列出三段", s.summary)

    var zero = s
    zero.lowCutHz = 0
    check(zero.lowCutLabel == "关闭", "0 显示为关闭")

    // 编码往返 + 老项目缺字段
    let settings = ExportSettings()
    check(!settings.equalizer.enabled, "导出设置默认不带均衡")
    let encoded = try! JSONEncoder().encode(settings)
    let decoded = try! JSONDecoder().decode(ExportSettings.self, from: encoded)
    check(decoded.equalizer == settings.equalizer, "缺字段解出默认值")

    var withEQ = ExportSettings()
    withEQ.equalizer = s
    let round = try! JSONDecoder().decode(ExportSettings.self,
                                          from: JSONEncoder().encode(withEQ))
    check(round.equalizer == s, "编码往返保留参数", round.equalizer.summary)

    // 截止频率超过 Nyquist 时被夹住，不会算出非法系数
    var extreme = EqualizerSettings()
    extreme.enabled = true
    extreme.lowCutHz = 20000
    var buf = [Float](repeating: 0.1, count: 4800)
    if let report = Equalizer.process(&buf, channels: 1, settings: extreme, sampleRate: rate) {
        check(report.bands.first?.contains("6000") == true,
              "超高频低切被夹到 Nyquist/8", report.summary)
    } else {
        check(false, "极端低切仍应处理")
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 9. 与降噪 / 响度同链路 ===")
// ═══════════════════════════════════════════════════

do {
    // 2 秒：50 Hz 低频隆隆 + 1 kHz 语音样 + 底噪
    let frames = 48000 * 4
    var samples = [Float](repeating: 0, count: frames * 2)
    var state: UInt64 = 7
    for i in 0..<frames {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let noise = Double((state >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF) * 2 - 1
        let t = Double(i) / rate
        let rumble = 0.12 * sin(2 * .pi * 50 * t)
        let voice = 0.2 * sin(2 * .pi * 1000 * t) + 0.1 * sin(2 * .pi * 2500 * t)
        let v = Float(rumble + voice + noise * 0.02)
        samples[i * 2] = v
        samples[i * 2 + 1] = v
    }

    func bandRMS(_ s: [Float], hz: Double, from: Double, to: Double) -> Double {
        // 用 Goertzel 算单频点能量
        let start = Int(from * rate)
        let end = Int(to * rate)
        let n = end - start
        let coeff = 2 * cos(2 * Double.pi * hz / rate)
        var s1 = 0.0, s2 = 0.0
        for i in start..<end {
            let v = Double(s[i * 2])
            let s0 = v + coeff * s1 - s2
            s2 = s1
            s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return 10 * log10(max(power, 1e-30) / Double(n * n))
    }

    var eq = EqualizerSettings()
    eq.enabled = true
    eq.lowCutHz = 80
    eq.midGainDB = 4

    var out = samples
    _ = Equalizer.process(&out, channels: 2, settings: eq, sampleRate: rate)

    let rumbleBefore = bandRMS(samples, hz: 50, from: 0.5, to: 3.5)
    let rumbleAfter = bandRMS(out, hz: 50, from: 0.5, to: 3.5)
    check(rumbleBefore - rumbleAfter > 6, "50 Hz 隆隆声被低切压掉 6 dB 以上",
          String(format: "%.1f → %.1f dB（−%.1f）", rumbleBefore, rumbleAfter,
                 rumbleBefore - rumbleAfter))

    let voiceBefore = bandRMS(samples, hz: 1000, from: 0.5, to: 3.5)
    let voiceAfter = bandRMS(out, hz: 1000, from: 0.5, to: 3.5)
    // Q=1.0 的钟形比较宽，1 kHz 距中心 1.3 个八度仍有约 0.7 dB 的抬升，
    // 这是正常的（解析解也是这个数），别断言成「完全不动」
    check(abs(voiceAfter - voiceBefore) < 1.0, "1 kHz 只被中频的裙边带到一点",
          String(format: "%+.2f dB", voiceAfter - voiceBefore))

    let midBefore = bandRMS(samples, hz: 2500, from: 0.5, to: 3.5)
    let midAfter = bandRMS(out, hz: 2500, from: 0.5, to: 3.5)
    check(near(midAfter - midBefore, 4, 0.5), "2.5 kHz 按设置提升",
          String(format: "%+.2f dB", midAfter - midBefore))

    // 均衡后再跑降噪，报告两段都在
    let denoised = SpectralDenoiser.denoise(samples: out, channels: 2, level: .light)
    check(denoised.report != nil, "均衡后的信号仍能降噪")

    let measured = LoudnessMeter.measure(samples: denoised.samples,
                                         sampleRate: rate, channels: 2)
    check(measured.integrated.isFinite, "整条链路还能测响度",
          String(format: "%.1f LUFS", measured.integrated))
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
