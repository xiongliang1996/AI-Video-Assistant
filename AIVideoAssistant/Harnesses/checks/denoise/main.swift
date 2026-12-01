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

// ═══════════════════════════════════════════════════
print("=== 1. FFT 正确性 ===")
// ═══════════════════════════════════════════════════

/// 朴素 DFT，当对照基准
func naiveDFT(_ x: [Float]) -> [(re: Double, im: Double)] {
    let n = x.count
    var out = [(re: Double, im: Double)](repeating: (0, 0), count: n)
    for k in 0..<n {
        var re = 0.0, im = 0.0
        for i in 0..<n {
            let angle = -2 * Double.pi * Double(k) * Double(i) / Double(n)
            re += Double(x[i]) * cos(angle)
            im += Double(x[i]) * sin(angle)
        }
        out[k] = (re, im)
    }
    return out
}

do {
    // 小尺寸先跟朴素 DFT 逐个频点比
    let n = 64
    var signal = [Float](repeating: 0, count: n)
    for i in 0..<n {
        signal[i] = Float(sin(2 * Double.pi * 5 * Double(i) / Double(n))
                          + 0.5 * cos(2 * Double.pi * 13 * Double(i) / Double(n)))
    }
    let reference = naiveDFT(signal)

    let fft = RealFFT(n: n)
    var re = signal
    var im = [Float](repeating: 0, count: n)
    fft.forward(&re, &im)

    var maxDiff = 0.0
    for k in 0..<n {
        maxDiff = max(maxDiff, abs(Double(re[k]) - reference[k].re))
        maxDiff = max(maxDiff, abs(Double(im[k]) - reference[k].im))
    }
    check(maxDiff < 1e-3, "N=64 与朴素 DFT 一致", String(format: "最大差 %.2e", maxDiff))

    // 峰值频点：sin(5) + 0.5cos(13) → |X[5]| = N/2，|X[13]| = N/4
    // 注意纯正弦的谱是纯虚数，要看模而不是实部
    let mag5 = sqrt(Double(re[5]) * Double(re[5]) + Double(im[5]) * Double(im[5]))
    let mag13 = sqrt(Double(re[13]) * Double(re[13]) + Double(im[13]) * Double(im[13]))
    check(near(mag5, Double(n) / 2, 1.0),
          "第 5 个频点幅度 = N/2", String(format: "%.2f", mag5))
    check(near(mag13, Double(n) / 4, 1.0),
          "第 13 个频点幅度 = N/4（余弦的幅度也是一半）", String(format: "%.2f", mag13))
    check(abs(re[0]) < 0.01 && abs(re[7]) < 0.01, "非峰值频点接近 0")

    // 逆变换还原
    fft.inverse(&re, &im)
    var roundTrip = 0.0
    for i in 0..<n { roundTrip = max(roundTrip, abs(Double(re[i]) - Double(signal[i]))) }
    check(roundTrip < 1e-4, "forward + inverse 还原原始信号",
          String(format: "最大误差 %.2e", roundTrip))
}

do {
    // 生产尺寸也验一次：单个正弦的能量必须精确落在一个频点上
    let n = SpectralDenoiser.fftSize
    let binIndex = 40
    var signal = [Float](repeating: 0, count: n)
    for i in 0..<n {
        signal[i] = Float(sin(2 * Double.pi * Double(binIndex) * Double(i) / Double(n)))
    }
    let fft = RealFFT(n: n)
    var re = signal
    var im = [Float](repeating: 0, count: n)
    fft.forward(&re, &im)

    var peak = 0.0
    for k in 0..<(n / 2) {
        let value = Double(re[k]) * Double(re[k]) + Double(im[k]) * Double(im[k])
        if value > peak { peak = value }
    }
    let atBin = Double(re[binIndex]) * Double(re[binIndex]) + Double(im[binIndex]) * Double(im[binIndex])
    check(near(atBin, peak, 1.0), "N=1024 时能量集中在目标频点",
          String(format: "%.0f / %.0f", atBin, peak))
    check(near(atBin, pow(Double(n) / 2, 2), 500),
          "幅度符合 N/2 的理论值", String(format: "%.0f", sqrt(atBin)))
}

// ═══════════════════════════════════════════════════
print("\n=== 2. 窗与重叠相加 ===")
// ═══════════════════════════════════════════════════

do {
    let n = SpectralDenoiser.fftSize
    let hop = SpectralDenoiser.hop
    let window = SpectralDenoiser.sqrtHann(n)

    check(window.count == n, "窗长等于 FFT 长度")
    check(abs(window[0]) < 1e-6, "sqrt-Hann 首点为 0", String(format: "%.2e", window[0]))
    check(abs(window[n / 2] - 1) < 1e-5, "中点接近 1", String(format: "%.4f", window[n / 2]))
    check(window.allSatisfy { $0 >= 0 && $0 <= 1 }, "全部落在 0…1")

    // sqrt-Hann² = Hann，hop = N/4 时窗和是常数 1.5
    var sum = [Double](repeating: 0, count: n * 3)
    for frame in 0..<8 {
        let base = frame * hop
        for i in 0..<n {
            sum[base + i] += Double(window[i] * window[i])
        }
    }
    // 只看被 4 帧完整覆盖的中段（每点至少 4 帧重叠才算得准）
    let lo = n
    let hi = n * 2
    var minSum = Double.infinity, maxSum = 0.0
    for i in lo..<hi {
        minSum = min(minSum, sum[i])
        maxSum = max(maxSum, sum[i])
    }
    check(maxSum - minSum < 1e-4, "重叠相加后窗和是常数（COLA）",
          String(format: "%.6f…%.6f", minSum, maxSum))
    // sqrt-Hann 的平方是 Hann，4 帧重叠 → 4 × 0.5 = 2.0
    check(near(minSum, 2.0, 0.01), "常数值 = 2.0（Hann 窗 N/4 重叠）",
          String(format: "%.4f", minSum))
}

// ═══════════════════════════════════════════════════
print("\n=== 3. 噪声谱估计 ===")
// ═══════════════════════════════════════════════════

/// 可复现的白噪声（LCG），避免每次跑结果都不一样
func whiteNoise(frames: Int, amplitude: Double, seed: UInt64) -> [Float] {
    var state = seed
    var out = [Float](repeating: 0, count: frames)
    for i in 0..<frames {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let u = Double((state >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
        out[i] = Float((u * 2 - 1) * amplitude)
    }
    return out
}

do {
    let frames = 48000 * 2
    let noise = whiteNoise(frames: frames, amplitude: 0.05, seed: 7)
    let estimate = SpectralDenoiser.estimateNoise(noise, channels: 1, frames: frames)

    check(estimate.sampledFrames > 0, "有抽样帧", "\(estimate.sampledFrames)")
    check(estimate.power.count == SpectralDenoiser.fftSize / 2 + 1, "噪声谱长度 = 单边频点数",
          "\(estimate.power.count)")

    // 白噪声的功率谱应该大致平坦：最高与最低的差不能太离谱
    let values = estimate.power.filter { $0 > 0 }
    let lo = values.min() ?? 0
    let hi = values.max() ?? 0
    let spread = 10 * log10(Double(hi / max(lo, 1e-20)))
    check(spread < 25, "白噪声谱基本平坦（离散度 < 25 dB）",
          String(format: "%.1f dB", spread))
}

do {
    // 前 1 秒纯噪声、后 1 秒加正弦：噪声谱不该把正弦当噪声
    let frames = 48000 * 2
    var signal = whiteNoise(frames: frames, amplitude: 0.03, seed: 11)
    for i in (48000..<frames) {
        signal[i] += Float(0.4 * sin(2 * Double.pi * 1000 * Double(i) / 48000))
    }
    let estimate = SpectralDenoiser.estimateNoise(signal, channels: 1, frames: frames)

    // 1000 Hz 对应的频点 = 1000 / (48000/1024) ≈ 21.3
    let bin = Int((1000.0 / (48000.0 / Double(SpectralDenoiser.fftSize))).rounded())
    let tonePower = estimate.power[bin]
    let neighbor = estimate.power[max(0, bin - 8)]
    let ratio = 10 * log10(Double(tonePower / max(neighbor, 1e-20)))
    check(ratio < 6, "正弦所在频点没被当成噪声（与邻点差 < 6 dB）",
          String(format: "%.1f dB", ratio))
}

do {
    let frames = 48000
    let silence = [Float](repeating: 0, count: frames)
    let estimate = SpectralDenoiser.estimateNoise(silence, channels: 1, frames: frames)
    check(estimate.power.allSatisfy { $0 == 0 }, "全静音时噪声谱全 0")
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 降噪效果 ===")
// ═══════════════════════════════════════════════════

/// 口播模拟：有声段两个谐波，静音段只有噪声
func speechLike(frames: Int, noiseAmplitude: Double = 0.02, seed: UInt64 = 3) -> [Float] {
    var signal = whiteNoise(frames: frames, amplitude: noiseAmplitude, seed: seed)
    let rate = 48000.0
    for i in 0..<frames {
        let t = Double(i) / rate
        // 0.5–1.5 与 2.0–2.8 有声，其余是停顿
        let voiced = (t >= 0.5 && t < 1.5) || (t >= 2.0 && t < 2.8)
        guard voiced else { continue }
        let tone = 0.28 * sin(2 * .pi * 180 * t)
            + 0.16 * sin(2 * .pi * 360 * t)
            + 0.08 * sin(2 * .pi * 720 * t)
        signal[i] += Float(tone)
    }
    return signal
}

func rms(_ samples: [Float], from: Double, to: Double, sampleRate: Double = 48000) -> Double {
    let start = max(0, Int(from * sampleRate))
    let end = min(samples.count, Int(to * sampleRate))
    guard end > start else { return 0 }
    var sum = 0.0
    for i in start..<end {
        let v = Double(samples[i])
        sum += v * v
    }
    return sqrt(sum / Double(end - start))
}

do {
    let frames = 48000 * 3
    let original = speechLike(frames: frames)

    for level in [DenoiseLevel.light, .medium, .strong] {
        let (cleaned, report) = SpectralDenoiser.denoise(samples: original,
                                                         channels: 1,
                                                         level: level)
        check(cleaned.count == original.count, "\(level.label)：长度不变")

        let quietBefore = rms(original, from: 0.1, to: 0.45)
        let quietAfter = rms(cleaned, from: 0.1, to: 0.45)
        let quietDrop = 20 * log10(quietBefore / max(quietAfter, 1e-9))

        let voiceBefore = rms(original, from: 0.7, to: 1.3)
        let voiceAfter = rms(cleaned, from: 0.7, to: 1.3)
        let voiceDrop = 20 * log10(voiceBefore / max(voiceAfter, 1e-9))

        check(quietDrop > 6, "\(level.label)：停顿段噪声下降 > 6 dB",
              String(format: "%.1f dB", quietDrop))
        check(voiceDrop < 2.0, "\(level.label)：有声段基本保住",
              String(format: "掉 %.1f dB", voiceDrop))
        check(quietDrop > voiceDrop, "\(level.label)：噪声掉得比人声多",
              String(format: "%.1f vs %.1f", quietDrop, voiceDrop))

        if let report {
            check(report.reductionDB > 0, "\(level.label)：报告衰减量为正",
                  String(format: "%.2f dB", report.reductionDB))
            check(report.noiseFloorDB.isFinite && report.noiseFloorDB < 0,
                  "\(level.label)：噪声底是负数 dBFS",
                  String(format: "%.1f", report.noiseFloorDB))
            check(report.sampledFrames > 0, "\(level.label)：有抽样帧")
            check(!report.summary.isEmpty, "\(level.label)：摘要非空", report.summary)
        } else {
            check(false, "\(level.label)：应该有报告")
        }
    }
}

do {
    // 档位越强，噪声压得越狠
    let frames = 48000 * 3
    let original = speechLike(frames: frames)
    var drops: [Double] = []
    for level in [DenoiseLevel.light, .medium, .strong] {
        let (cleaned, _) = SpectralDenoiser.denoise(samples: original, channels: 1, level: level)
        let before = rms(original, from: 0.1, to: 0.45)
        let after = rms(cleaned, from: 0.1, to: 0.45)
        drops.append(20 * log10(before / max(after, 1e-9)))
    }
    check(drops[1] >= drops[0] - 0.3, "中等 ≥ 轻度",
          String(format: "%.1f / %.1f", drops[1], drops[0]))
    check(drops[2] >= drops[1] - 0.3, "强力 ≥ 中等",
          String(format: "%.1f / %.1f", drops[2], drops[1]))
}

do {
    // 增益下限：纯噪声输入时，衰减不能无限大
    let frames = 48000 * 2
    let noise = whiteNoise(frames: frames, amplitude: 0.05, seed: 21)
    let (cleaned, _) = SpectralDenoiser.denoise(samples: noise, channels: 1, level: .medium)
    let before = rms(noise, from: 0.5, to: 1.5)
    let after = rms(cleaned, from: 0.5, to: 1.5)
    let drop = 20 * log10(before / max(after, 1e-9))
    let floorDB = -20 * log10(DenoiseLevel.medium.gainFloor)
    check(drop < floorDB + 6, "纯噪声也不会压到增益下限以下太多",
          String(format: "%.1f dB（下限 %.1f）", drop, floorDB))
    check(drop > 3, "纯噪声确实被压了", String(format: "%.1f dB", drop))
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 边界与结构 ===")
// ═══════════════════════════════════════════════════

do {
    let frames = 48000
    let original = speechLike(frames: frames)
    let (same, report) = SpectralDenoiser.denoise(samples: original, channels: 1, level: .off)
    check(same == original, "关闭时原样返回（逐样本相等）")
    check(report == nil, "关闭时没有报告")
}

do {
    let tiny = [Float](repeating: 0.1, count: 500)
    let (same, report) = SpectralDenoiser.denoise(samples: tiny, channels: 1, level: .strong)
    check(same == tiny, "短于两窗的素材原样返回")
    check(report == nil, "短素材没有报告")
}

do {
    let empty: [Float] = []
    let (same, report) = SpectralDenoiser.denoise(samples: empty, channels: 2, level: .medium)
    check(same.isEmpty && report == nil, "空输入不崩")
}

do {
    // 立体声：左有信号、右只有噪声 → 右该被压，左该保住
    let frames = 48000 * 3
    let mono = speechLike(frames: frames)
    var stereo = [Float](repeating: 0, count: frames * 2)
    let rightNoise = whiteNoise(frames: frames, amplitude: 0.02, seed: 99)
    for i in 0..<frames {
        stereo[i * 2] = mono[i]
        stereo[i * 2 + 1] = rightNoise[i]
    }
    let (cleaned, _) = SpectralDenoiser.denoise(samples: stereo, channels: 2, level: .medium)
    check(cleaned.count == stereo.count, "立体声长度不变")

    var leftVoiceBefore = 0.0, leftVoiceAfter = 0.0
    var rightQuietBefore = 0.0, rightQuietAfter = 0.0
    for i in Int(0.7 * 48000)..<Int(1.3 * 48000) {
        leftVoiceBefore += pow(Double(stereo[i * 2]), 2)
        leftVoiceAfter += pow(Double(cleaned[i * 2]), 2)
    }
    for i in Int(0.1 * 48000)..<Int(0.45 * 48000) {
        rightQuietBefore += pow(Double(stereo[i * 2 + 1]), 2)
        rightQuietAfter += pow(Double(cleaned[i * 2 + 1]), 2)
    }
    let leftDrop = 10 * log10(leftVoiceBefore / max(leftVoiceAfter, 1e-12))
    let rightDrop = 10 * log10(rightQuietBefore / max(rightQuietAfter, 1e-12))
    check(leftDrop < 2.0, "左声道人声保住", String(format: "掉 %.1f dB", leftDrop))
    check(rightDrop > 6, "右声道纯噪声被压", String(format: "%.1f dB", rightDrop))
}

do {
    // 降噪不该放大任何样本（增益恒 ≤ 1）
    let frames = 48000 * 2
    let original = speechLike(frames: frames)
    let (cleaned, _) = SpectralDenoiser.denoise(samples: original, channels: 1, level: .strong)
    let peakBefore = original.map { abs($0) }.max() ?? 0
    let peakAfter = cleaned.map { abs($0) }.max() ?? 0
    check(peakAfter <= peakBefore + 1e-5, "输出峰值不超过输入",
          String(format: "%.4f → %.4f", peakBefore, peakAfter))
}

do {
    // 首尾不能被归一化吃掉：片头片尾的 RMS 不该明显低于中段。
    //
    // 这里只用「首尾 vs 中段」的**相对**关系，不比绝对电平：
    // 常数信号在谱减里等价于「整段都是稳定噪声」，噪声谱正好等于信号谱，
    // 被削到增益下限是算法的正确行为。v1.47 之前它「原样通过」是因为
    // 噪声谱被直方图上限钳位、低估了 17 dB，属于 bug 的副作用，不是预期语义
    let frames = 48000 * 3
    let original = [Float](repeating: 0.2, count: frames)   // 常数信号，处处一样
    let (cleaned, _) = SpectralDenoiser.denoise(samples: original, channels: 1, level: .light)
    let head = rms(cleaned, from: 0.02, to: 0.05)
    let middle = rms(cleaned, from: 1.4, to: 1.6)
    let tail = rms(cleaned, from: 2.94, to: 2.97)
    check(head > middle * 0.85, "片头没被窗和归一化吃掉",
          String(format: "%.3f vs %.3f", head, middle))
    check(tail > middle * 0.85, "片尾没被窗和归一化吃掉",
          String(format: "%.3f vs %.3f", tail, middle))
    check(middle < 0.2 * 0.5, "常数信号被当成稳定噪声削掉（增益下限生效）",
          String(format: "%.3f", middle))
}

// ═══════════════════════════════════════════════════
print("\n=== 6. 枚举与文案 ===")
// ═══════════════════════════════════════════════════

do {
    check(DenoiseLevel.allCases.count == 4, "四档", "\(DenoiseLevel.allCases.count)")
    check(DenoiseLevel.allCases.map(\.label) == ["关闭", "轻度", "中等", "强力"], "标签顺序正确")
    check(DenoiseLevel.off.isActive == false, "关闭不是 active")
    check(DenoiseLevel.allCases.filter(\.isActive).count == 3, "其余三档都是 active")

    for level in DenoiseLevel.allCases {
        check(!level.note.isEmpty, "\(level.label)：有说明文案")
    }

    // rawValue 往返
    for level in DenoiseLevel.allCases {
        check(DenoiseLevel(rawValue: level.rawValue) == level, "\(level.label)：rawValue 往返")
    }
    check(DenoiseLevel(rawValue: "light") == .light, "rawValue 字面量稳定（项目文件兼容）")
    check(DenoiseLevel(rawValue: "nonsense") == nil, "未知值返回 nil")

    // 强度单调
    check(DenoiseLevel.light.overSubtraction <= DenoiseLevel.medium.overSubtraction, "过减因子单调")
    check(DenoiseLevel.medium.overSubtraction <= DenoiseLevel.strong.overSubtraction, "过减因子单调")
    check(DenoiseLevel.light.gainFloor >= DenoiseLevel.medium.gainFloor, "增益下限递减")
    check(DenoiseLevel.medium.gainFloor >= DenoiseLevel.strong.gainFloor, "增益下限递减")
}

do {
    // 项目文件里没有 denoise 字段时按关闭处理
    let json = #"{"resolution":"1080p","fps":30,"format":"mp4","quality":"高","fillMode":"fit","loudness":"off"}"#
    if let data = json.data(using: .utf8),
       let settings = try? JSONDecoder().decode(ExportSettings.self, from: data) {
        check(settings.denoise == .off, "老项目缺 denoise 字段时按关闭处理")
    } else {
        check(false, "老项目 JSON 能解码")
    }
}

do {
    var settings = ExportSettings()
    settings.denoise = .strong
    if let data = try? JSONEncoder().encode(settings),
       let back = try? JSONDecoder().decode(ExportSettings.self, from: data) {
        check(back.denoise == .strong, "denoise 往返")
    } else {
        check(false, "ExportSettings 编码往返")
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 7. 性能 ===")
// ═══════════════════════════════════════════════════

do {
    let frames = 48000 * 10
    var stereo = [Float](repeating: 0, count: frames * 2)
    let mono = speechLike(frames: frames)
    let noise = whiteNoise(frames: frames, amplitude: 0.015, seed: 5)
    for i in 0..<frames {
        stereo[i * 2] = mono[i]
        stereo[i * 2 + 1] = mono[i] + noise[i]
    }
    let start = Date()
    let (cleaned, report) = SpectralDenoiser.denoise(samples: stereo, channels: 2, level: .medium)
    let elapsed = Date().timeIntervalSince(start)
    check(cleaned.count == stereo.count, "10 秒立体声处理完成")
    // 注意：harness 用 swiftc 默认 -Onone 编译，比 release 慢 30–40 倍。
    // 这条只是防退化（比如误把 O(N²) 塞进内循环），不是真实性能。
    // release 下实测 10 秒立体声 0.11 s、10 分钟约 4 s
    check(elapsed < 8, "未优化构建下 10 秒素材 < 8 秒", String(format: "%.2f s", elapsed))
    if let report {
        print("     → \(report.summary)，抽样 \(report.sampledFrames) 帧")
    }
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
