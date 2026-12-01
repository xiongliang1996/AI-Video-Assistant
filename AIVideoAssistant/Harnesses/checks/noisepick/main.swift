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

/// 可复现的伪随机：同一个种子跑两遍得到同一段噪声
struct LCG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next01() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func uniform(_ a: Double) -> Double { (next01() * 2 - 1) * a }
}

func rms(_ samples: [Float], range: Range<Int>, channels: Int) -> Double {
    var sum = 0.0
    var count = 0
    for i in range {
        for c in 0..<channels {
            let v = Double(samples[i * channels + c])
            sum += v * v
            count += 1
        }
    }
    guard count > 0 else { return 0 }
    return sqrt(sum / Double(count))
}

func db(_ value: Double) -> Double { value > 0 ? 20 * log10(value) : -.infinity }

let rate = 48000
let ch = 2

// ═══════════════════════════════════════════════════
print("=== 1. NoiseSample 模型 ===")
// ═══════════════════════════════════════════════════

do {
    let s = NoiseSample(start: 1.2, end: 2.7)
    check(near(s.duration, 1.5, 1e-9), "duration 是 end − start", String(format: "%.3f", s.duration))
    check(s.isValid, "1.5 秒算有效")
    check(s.summary.contains("1.20") && s.summary.contains("2.70"), "summary 带两位小数", s.summary)

    let short = NoiseSample(start: 1.0, end: 1.1)
    check(!short.isValid, "0.1 秒低于下限", String(format: "min %.2f", NoiseSample.minimumDuration))

    let exactly = NoiseSample(start: 0, end: NoiseSample.minimumDuration)
    check(exactly.isValid, "正好等于下限算有效")

    // 反向区间：clamped 负责排序
    let reversed = NoiseSample(start: 3.0, end: 2.0)
    if let c = reversed.clamped(to: 10) {
        check(near(c.start, 2.0, 1e-9) && near(c.end, 3.0, 1e-9), "clamped 会把反向区间排正")
    } else {
        check(false, "clamped 会把反向区间排正")
    }

    // 越界裁剪
    if let c = NoiseSample(start: 8.0, end: 12.0).clamped(to: 10) {
        check(near(c.start, 8.0, 1e-9) && near(c.end, 10.0, 1e-9), "clamped 裁掉越界部分")
    } else {
        check(false, "clamped 裁掉越界部分")
    }

    // 整段都在素材之外
    check(NoiseSample(start: 20, end: 21).clamped(to: 10) == nil, "整段越界返回 nil")

    // 裁剪后短于下限
    check(NoiseSample(start: 9.95, end: 12).clamped(to: 10) == nil, "裁剪后太短也返回 nil")

    // 编码往返：老项目没有这个字段，解出来应该是 nil
    let settings = ExportSettings()
    check(settings.noiseSample == nil, "默认没有手动噪声段")
    let encoded = try! JSONEncoder().encode(settings)
    let decoded = try! JSONDecoder().decode(ExportSettings.self, from: encoded)
    check(decoded.noiseSample == nil, "缺字段解出来是 nil")

    var withSample = ExportSettings()
    withSample.noiseSample = NoiseSample(start: 0.5, end: 1.25)
    let round = try! JSONDecoder().decode(ExportSettings.self,
                                          from: JSONEncoder().encode(withSample))
    check(round.noiseSample == withSample.noiseSample, "编码往返保留区间",
          round.noiseSample?.summary ?? "nil")
}

// ═══════════════════════════════════════════════════
print("\n=== 2. 秒 → 采样帧换算 ===")
// ═══════════════════════════════════════════════════

do {
    let frames = rate * 5          // 5 秒
    let count = frames * ch

    let r = AudioMastering.noiseFrameRange(sample: NoiseSample(start: 1.0, end: 2.0),
                                           sampleRate: Double(rate),
                                           channels: ch,
                                           sampleCount: count)
    check(r == 48000..<96000, "1.0–2.0 秒 → 48000..<96000", r.map { "\($0.lowerBound)..<\($0.upperBound)" } ?? "nil")

    let reversed = AudioMastering.noiseFrameRange(sample: NoiseSample(start: 2.0, end: 1.0),
                                                  sampleRate: Double(rate),
                                                  channels: ch,
                                                  sampleCount: count)
    check(reversed == 48000..<96000, "反向区间同样换算正确")

    let outside = AudioMastering.noiseFrameRange(sample: NoiseSample(start: 10, end: 11),
                                                 sampleRate: Double(rate),
                                                 channels: ch,
                                                 sampleCount: count)
    check(outside == nil, "整段越界返回 nil")

    let partially = AudioMastering.noiseFrameRange(sample: NoiseSample(start: 4, end: 9),
                                                   sampleRate: Double(rate),
                                                   channels: ch,
                                                   sampleCount: count)
    check(partially == 192000..<240000, "部分越界裁到结尾",
          partially.map { "\($0.lowerBound)..<\($0.upperBound)" } ?? "nil")

    // 1024 帧 = 21 ms，低于这个数就该退回自动
    let tiny = AudioMastering.noiseFrameRange(sample: NoiseSample(start: 1.0, end: 1.01),
                                              sampleRate: Double(rate),
                                              channels: ch,
                                              sampleCount: count)
    check(tiny == nil, "短于一个 FFT 窗返回 nil")

    let justEnough = AudioMastering.noiseFrameRange(
        sample: NoiseSample(start: 1.0, end: 1.0 + Double(SpectralDenoiser.fftSize) / Double(rate)),
        sampleRate: Double(rate), channels: ch, sampleCount: count)
    check(justEnough != nil, "正好一个窗可用")

    check(AudioMastering.noiseFrameRange(sample: nil, sampleRate: Double(rate),
                                         channels: ch, sampleCount: count) == nil,
          "nil 输入返回 nil")

    // 单声道也要按帧数（不是样本数）换算
    let mono = AudioMastering.noiseFrameRange(sample: NoiseSample(start: 1.0, end: 2.0),
                                              sampleRate: Double(rate),
                                              channels: 1,
                                              sampleCount: frames)
    check(mono == 48000..<96000, "单声道换算一致")
}

// ═══════════════════════════════════════════════════
print("\n=== 3. 区间均值噪声谱 ===")
// ═══════════════════════════════════════════════════

/// 白噪经过 sqrt-Hann 窗后的单边功率谱理论期望：σ² · Σw²，Σw² = n/2
func theoreticalPower(amplitude: Float) -> Double {
    let sigma2 = Double(amplitude) * Double(amplitude) / 3   // 均匀分布方差
    return sigma2 * Double(SpectralDenoiser.fftSize) / 2
}

func median(_ values: [Float]) -> Double {
    let sorted = values.map(Double.init).sorted()
    guard !sorted.isEmpty else { return 0 }
    return sorted[sorted.count / 2]
}

do {
    // 2 秒平稳白噪，幅度 0.02
    let seconds = 2
    let frames = rate * seconds
    var rng = LCG(seed: 0xC0FFEE)
    var noise = [Float](repeating: 0, count: frames * ch)
    for i in 0..<frames {
        let v = Float(rng.uniform(0.02))
        noise[i * ch] = v
        noise[i * ch + 1] = v
    }

    let estimate = SpectralDenoiser.estimateNoiseInRange(noise, channels: ch,
                                                        frames: frames,
                                                        range: 0..<frames)
    check(estimate != nil, "2 秒纯噪声能估出谱")
    if let estimate {
        let expected = theoreticalPower(amplitude: 0.02)
        let got = median(estimate.power)
        let errorDB = 10 * log10(got / expected)
        check(abs(errorDB) < 1.0, "功率谱与理论值一致（σ²·n/2）",
              String(format: "实测 %.3e / 理论 %.3e（%+.2f dB）", got, expected, errorDB))
        check(estimate.sampledFrames > 300, "2 秒按 hop 步进约 370 帧",
              "\(estimate.sampledFrames) 帧")
    }

    // 太短的区间估不出来
    let tooShort = SpectralDenoiser.estimateNoiseInRange(noise, channels: ch,
                                                         frames: frames,
                                                         range: 100..<200)
    check(tooShort == nil, "短于一个窗返回 nil")

    // 越界的区间要夹住而不是崩
    let clamped = SpectralDenoiser.estimateNoiseInRange(noise, channels: ch,
                                                        frames: frames,
                                                        range: 0..<(frames * 2))
    check(clamped != nil, "越界区间自动夹到结尾")
}

do {
    // 非平稳：前 1 秒幅度 0.01，后 1 秒幅度 0.03，整段当区间
    // 均值应该落在两者之间；只累加最后一帧的实现会明显偏高
    let seconds = 2
    let frames = rate * seconds
    let half = frames / 2
    var rng = LCG(seed: 0x1234)
    var noise = [Float](repeating: 0, count: frames * ch)
    for i in 0..<frames {
        let amp = i < half ? 0.01 : 0.03
        let v = Float(rng.uniform(amp))
        noise[i * ch] = v
        noise[i * ch + 1] = v
    }

    if let estimate = SpectralDenoiser.estimateNoiseInRange(noise, channels: ch,
                                                            frames: frames,
                                                            range: 0..<frames) {
        let got = median(estimate.power)
        let quiet = theoreticalPower(amplitude: 0.01)
        let loud = theoreticalPower(amplitude: 0.03)
        let expected = (quiet + loud) / 2
        let errorDB = 10 * log10(got / expected)
        let vsLoudDB = 10 * log10(got / loud)
        check(abs(errorDB) < 1.5, "非平稳区间取的是均值不是末帧",
              String(format: "实测 %.3e / 均值 %.3e（%+.2f dB）", got, expected, errorDB))
        check(vsLoudDB < -1.5, "明显低于「只留最后一帧」会得到的值",
              String(format: "比响的那段低 %.2f dB", -vsLoudDB))
    } else {
        check(false, "非平稳区间能估出谱")
    }

    // 只框安静那半段：应该接近 0.01 的理论值
    if let estimate = SpectralDenoiser.estimateNoiseInRange(noise, channels: ch,
                                                            frames: frames,
                                                            range: 0..<half) {
        let got = median(estimate.power)
        let quiet = theoreticalPower(amplitude: 0.01)
        let errorDB = 10 * log10(got / quiet)
        check(abs(errorDB) < 1.0, "只框安静段时估到的是安静段",
              String(format: "%+.2f dB", errorDB))
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 手动区间 vs 自动分位 ===")
// ═══════════════════════════════════════════════════

do {
    // 6 秒素材：底噪 0.02 全程都在，只有前 0.5 秒是纯噪声，之后一直有人声。
    // 自动估计取 20% 分位，也就是 1.2 秒那个位置——早就进人声了，谱会被估高
    let seconds = 6
    let frames = rate * seconds
    let cleanFrames = rate / 2
    var rng = LCG(seed: 0xBEEF)
    var mixed = [Float](repeating: 0, count: frames * ch)
    var pure = [Float](repeating: 0, count: frames * ch)
    for i in 0..<frames {
        let v = Float(rng.uniform(0.02))
        pure[i * ch] = v; pure[i * ch + 1] = v
        let t = Double(i) / Double(rate)
        // 人声只在 0.5 秒之后出现，幅度 0.15
        let voice: Float = t >= 0.5 ? Float(0.15 * sin(2 * Double.pi * 220 * t)) : 0
        mixed[i * ch] = v + voice
        mixed[i * ch + 1] = v + voice
    }

    // 参考：纯噪声信号前 0.5 秒的估计
    let reference = SpectralDenoiser.estimateNoiseInRange(pure, channels: ch, frames: frames,
                                                          range: 0..<cleanFrames)
    // 手动：混合信号前 0.5 秒（这一段没人声，内容与 pure 完全相同）
    let manual = SpectralDenoiser.estimateNoiseInRange(mixed, channels: ch, frames: frames,
                                                       range: 0..<cleanFrames)
    // 自动：整段分位
    let autoEstimate = SpectralDenoiser.estimateNoise(mixed, channels: ch, frames: frames)

    if let reference, let manual {
        let auto = autoEstimate
        var maxDiff = 0.0
        for k in 0..<reference.power.count {
            let a = Double(reference.power[k])
            let b = Double(manual.power[k])
            guard a > 0, b > 0 else { continue }
            maxDiff = max(maxDiff, abs(10 * log10(b / a)))
        }
        check(maxDiff < 0.01, "手动区间与同位置纯噪声逐频点一致",
              String(format: "最大差 %.4f dB", maxDiff))

        let refMedian = median(reference.power)
        check(near(manualMedian(manual), refMedian, refMedian * 0.05),
              "手动估计没有多乘分位偏置补偿")

        // 自动估计把「持续人声的频点」当成了噪声：220 Hz 附近那一格的功率
        // 会高出真实噪声一个数量级，降噪于是把人声基频一起削掉
        let voiceBin = Int((220.0 / 48000.0 * Double(SpectralDenoiser.fftSize)).rounded())
        var refPeak = 0.0
        var autoPeak = 0.0
        var manualPeak = 0.0
        for k in (voiceBin - 2)...(voiceBin + 2) {
            guard k >= 0, k < reference.power.count else { continue }
            refPeak = max(refPeak, Double(reference.power[k]))
            autoPeak = max(autoPeak, Double(auto.power[k]))
            manualPeak = max(manualPeak, Double(manual.power[k]))
        }
        check(10 * log10(autoPeak / refPeak) > 6,
              "自动谱在 220 Hz 附近把人声当成噪声",
              String(format: "比真值高 %.1f dB", 10 * log10(autoPeak / refPeak)))
        check(abs(10 * log10(manualPeak / refPeak)) < 0.01,
              "手动谱在 220 Hz 附近仍是真噪声值",
              String(format: "%+.4f dB", 10 * log10(manualPeak / refPeak)))

        // 落到听感上：同一段素材，自动估计会把人声基频削掉，手动不会
        let manualOut = SpectralDenoiser.denoise(samples: mixed, channels: ch,
                                                 level: .medium,
                                                 noiseRange: 0..<cleanFrames)
        let autoOut = SpectralDenoiser.denoise(samples: mixed, channels: ch, level: .medium)
        let voiceRange = (rate * 2)..<(rate * 5)
        let dry = db(rms(mixed, range: voiceRange, channels: ch))
        let manualVoice = db(rms(manualOut.samples, range: voiceRange, channels: ch))
        let autoVoice = db(rms(autoOut.samples, range: voiceRange, channels: ch))
        check(dry - manualVoice < 1.0, "手动噪声段几乎不动人声",
              String(format: "%.1f → %.1f dB（−%.2f）", dry, manualVoice, dry - manualVoice))
        // 人声远强于噪声时，即使谱被污染 20 dB，该频点的增益仍接近 1，
        // 所以「自动削人声更多」在合成信号上测不出来。真实素材里的表现是
        // 中频发闷 / 尾音断续，属于听感范畴，这里只记录不判定。
        print(String(format: "     → 自动估计降噪后同段人声 %.1f dB（−%.2f）",
                     autoVoice, dry - autoVoice))
    } else {
        check(false, "三条估计都能算出来")
    }
}

func manualMedian(_ estimate: SpectralDenoiser.NoiseEstimate) -> Double {
    median(estimate.power)
}

// ═══════════════════════════════════════════════════
print("\n=== 5. denoise 集成 ===")
// ═══════════════════════════════════════════════════

do {
    // 2 秒纯噪声 + 3 秒人声 + 1 秒纯噪声
    let seconds = 6
    let frames = rate * seconds
    var rng = LCG(seed: 0x5EED)
    var signal = [Float](repeating: 0, count: frames * ch)
    for i in 0..<frames {
        let v = Float(rng.uniform(0.02))
        let t = Double(i) / Double(rate)
        var voice: Float = 0
        if t >= 2.0 && t < 5.0 {
            voice = Float(0.2 * sin(2 * Double.pi * 220 * t)
                          + 0.08 * sin(2 * Double.pi * 660 * t))
        }
        signal[i * ch] = v + voice
        signal[i * ch + 1] = v + voice
    }

    let range = 0..<(rate * 2)
    let manual = SpectralDenoiser.denoise(samples: signal, channels: ch,
                                          level: .medium, noiseRange: range)
    check(manual.report != nil, "手动区间降噪有报告")
    if let report = manual.report {
        check(report.noiseSource == .manual, "报告标记为手动噪声段")
        check(report.summary.contains("手动噪声段"), "摘要里写明来源", report.summary)
        check(report.sampledFrames > 300, "报告里带采样帧数", "\(report.sampledFrames) 帧")
    }

    // 前 2 秒是纯噪声，应该被明显压下去
    let before = db(rms(signal, range: 0..<rate, channels: ch))
    let after = db(rms(manual.samples, range: 0..<rate, channels: ch))
    check(before - after > 6, "纯噪声段被压低 6 dB 以上",
          String(format: "%.1f → %.1f dB（−%.1f）", before, after, before - after))

    // 人声段：220 Hz 的基频能量要保住
    let voiceBefore = db(rms(signal, range: (rate * 3)..<(rate * 4), channels: ch))
    let voiceAfter = db(rms(manual.samples, range: (rate * 3)..<(rate * 4), channels: ch))
    check(voiceBefore - voiceAfter < 3, "人声段衰减小于 3 dB",
          String(format: "%.1f → %.1f dB", voiceBefore, voiceAfter))

    // 自动路径照旧
    let auto = SpectralDenoiser.denoise(samples: signal, channels: ch, level: .medium)
    check(auto.report?.noiseSource == .auto, "不给区间时是自动估计")
    check(auto.report?.summary.contains("手动") == false, "自动的摘要不提手动")

    // 区间太短 → 退回自动，不报错
    let tooShort = SpectralDenoiser.denoise(samples: signal, channels: ch,
                                            level: .medium, noiseRange: 0..<500)
    check(tooShort.report?.noiseSource == .auto, "区间太短退回自动估计")
    check(tooShort.samples.count == signal.count, "退回后依然输出等长音频")

    // 区间越界 → 夹住，照样手动
    let overrun = SpectralDenoiser.denoise(samples: signal, channels: ch,
                                           level: .medium,
                                           noiseRange: 0..<(frames * 3))
    check(overrun.report?.noiseSource == .manual, "越界区间夹到结尾后仍走手动")

    // 关闭档位时原样返回
    let off = SpectralDenoiser.denoise(samples: signal, channels: ch,
                                       level: .off, noiseRange: range)
    check(off.report == nil, "关闭档位不处理")
    check(off.samples == signal, "关闭档位样本原样返回")

    // 三种强度都应该比不降噪干净
    for level in [DenoiseLevel.light, .medium, .strong] {
        let result = SpectralDenoiser.denoise(samples: signal, channels: ch,
                                              level: level, noiseRange: range)
        let residual = db(rms(result.samples, range: 0..<rate, channels: ch))
        check(residual < before - 3, "\(level.label)档压低纯噪声段",
              String(format: "%.1f dB", residual))
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 6. 响度链路一起跑 ===")
// ═══════════════════════════════════════════════════

do {
    // 只验证「降噪 + 响度」组合时降噪报告不丢、顺序没反
    let seconds = 4
    let frames = rate * seconds
    var rng = LCG(seed: 0xABCD)
    var signal = [Float](repeating: 0, count: frames * ch)
    for i in 0..<frames {
        let v = Float(rng.uniform(0.02))
        let t = Double(i) / Double(rate)
        let voice: Float = t >= 0.5 ? Float(0.25 * sin(2 * Double.pi * 200 * t)) : 0
        signal[i * ch] = v + voice
        signal[i * ch + 1] = v + voice
    }

    let range = 0..<(rate / 2)
    let denoised = SpectralDenoiser.denoise(samples: signal, channels: ch,
                                            level: .medium, noiseRange: range)
    check(denoised.report?.noiseSource == .manual, "组合链路里降噪走手动区间")

    let measured = LoudnessMeter.measure(samples: denoised.samples,
                                         sampleRate: Double(rate),
                                         channels: ch)
    check(measured.integrated.isFinite, "降噪后还能测出响度",
          String(format: "%.1f LUFS", measured.integrated))

    let gain = LoudnessMeter.gain(measured: measured, target: -14, peakCeiling: -1)
    check(gain.gain.isFinite, "增益决策可用", String(format: "%+.1f dB", gain.gain))
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
