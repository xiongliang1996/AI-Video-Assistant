import Foundation
import AVFoundation
import AppKit

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, _ detail: String = "") {
    if condition {
        passed += 1
        print("  ✅ \(name)" + (detail.isEmpty ? "" : " · \(detail)"))
    } else {
        failed += 1
        print("  ❌ \(name)" + (detail.isEmpty ? "" : " · \(detail)"))
    }
}

func near(_ a: Double, _ b: Double, _ tol: Double = 0.001) -> Bool {
    abs(a - b) <= tol
}

let root = "/tmp/aiva-pip/loudness"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
let renderSize = CGSize(width: 640, height: 360)

// ═══════════════════════════════════════════════════
print("\n=== 1. 响度基准（K 加权 + 积分） ===")
// ═══════════════════════════════════════════════════

func sine(sampleRate: Double, seconds: Double,
          amplitude: Double, frequency: Double = 997,
          phase: Double = 0, channels: Int = 2) -> [Float] {
    let frames = Int(sampleRate * seconds)
    var out = [Float](repeating: 0, count: frames * channels)
    for i in 0..<frames {
        let v = Float(amplitude * sin(2 * .pi * frequency * Double(i) / sampleRate + phase))
        for c in 0..<channels { out[i * channels + c] = v }
    }
    return out
}

// BS.1770 的官方基准点是**单声道**满幅 997 Hz 正弦 = −3.01 LUFS。
// 立体声两个通道同相满幅，能量翻倍，所以是 0 LUFS（−0.691 + K 加权的 +0.69）
let monoFull = sine(sampleRate: 48000, seconds: 3, amplitude: 1.0, channels: 1)
let monoFullResult = LoudnessMeter.measure(samples: monoFull, sampleRate: 48000, channels: 1)
check(near(monoFullResult.integrated, -3.01, 0.25), "单声道满幅 997Hz = −3.01 LUFS（标准基准）",
      String(format: "%.2f", monoFullResult.integrated))

let full = sine(sampleRate: 48000, seconds: 3, amplitude: 1.0)
let fullResult = LoudnessMeter.measure(samples: full, sampleRate: 48000, channels: 2)
check(near(fullResult.integrated, 0.0, 0.25), "立体声满幅（两通道同相）= 0 LUFS",
      String(format: "%.2f", fullResult.integrated))
check(fullResult.gatedBlocks > 0, "有块通过门限", "\(fullResult.gatedBlocks)/\(fullResult.totalBlocks)")
check(fullResult.totalBlocks > 20, "3 秒切成 20 块以上（400ms 块 / 100ms 步长）",
      "\(fullResult.totalBlocks)")

// 振幅减半 = −6.02 dB
let half = sine(sampleRate: 48000, seconds: 3, amplitude: 0.5)
let halfResult = LoudnessMeter.measure(samples: half, sampleRate: 48000, channels: 2)
check(near(halfResult.integrated, -6.02, 0.25), "立体声半幅 = −6.02 LUFS",
      String(format: "%.2f", halfResult.integrated))

// 44.1 kHz 下系数必须现算，不能硬编码 48k
let at441 = sine(sampleRate: 44100, seconds: 3, amplitude: 0.5)
let at441Result = LoudnessMeter.measure(samples: at441, sampleRate: 44100, channels: 2)
check(near(at441Result.integrated, -6.02, 0.3), "44.1kHz 同样得 −6.02（系数按采样率算）",
      String(format: "%.2f", at441Result.integrated))
check(near(at441Result.integrated, halfResult.integrated, 0.15),
      "44.1k 与 48k 差在 0.15 dB 内",
      String(format: "%.3f", abs(at441Result.integrated - halfResult.integrated)))

// 单声道
let mono = sine(sampleRate: 48000, seconds: 3, amplitude: 0.5, channels: 1)
let monoResult = LoudnessMeter.measure(samples: mono, sampleRate: 48000, channels: 1)
check(near(monoResult.integrated, -9.03, 0.3), "单声道半幅 = −9.03（比立体声低 3 dB）",
      String(format: "%.2f", monoResult.integrated))

// ═══════════════════════════════════════════════════
print("\n=== 2. 门限 ===")
// ═══════════════════════════════════════════════════

let silence = [Float](repeating: 0, count: 48000 * 2 * 3)
let silentResult = LoudnessMeter.measure(samples: silence, sampleRate: 48000, channels: 2)
check(silentResult.isSilent, "全静音判为静音")
check(silentResult.integratedText == "静音", "静音的显示文案", silentResult.integratedText)

// −80 dBFS：低于绝对门限 −70
let veryQuiet = sine(sampleRate: 48000, seconds: 3, amplitude: pow(10, -80.0 / 20))
let quietResult = LoudnessMeter.measure(samples: veryQuiet, sampleRate: 48000, channels: 2)
check(quietResult.isSilent, "−80 dBFS 低于绝对门限 → 静音",
      String(format: "%.1f", quietResult.integrated))

// 前半有声、后半静音：门限要把静音块筛掉，结果仍等于有声那段的响度
var mixed = sine(sampleRate: 48000, seconds: 1.5, amplitude: 0.5)
mixed.append(contentsOf: [Float](repeating: 0, count: Int(48000 * 1.5) * 2))
let mixedResult = LoudnessMeter.measure(samples: mixed, sampleRate: 48000, channels: 2)
check(near(mixedResult.integrated, -6.02, 0.6), "静音段被门限筛掉，不拉低响度",
      String(format: "%.2f", mixedResult.integrated))
check(mixedResult.gatedBlocks < mixedResult.totalBlocks,
      "筛掉的块数少于总块数", "\(mixedResult.gatedBlocks)/\(mixedResult.totalBlocks)")

// 相对门限：大声段 + 明显小声段（但都在绝对门限以上）
var loudThenSoft = sine(sampleRate: 48000, seconds: 2, amplitude: 0.5)
loudThenSoft.append(contentsOf: sine(sampleRate: 48000, seconds: 2, amplitude: 0.005))
let gateResult = LoudnessMeter.measure(samples: loudThenSoft, sampleRate: 48000, channels: 2)
check(near(gateResult.integrated, -6.02, 0.6),
      "相对门限把 −46 dBFS 的段排除在外",
      String(format: "%.2f", gateResult.integrated))

// ═══════════════════════════════════════════════════
print("\n=== 3. 真峰值 ===")
// ═══════════════════════════════════════════════════

var impulse = [Float](repeating: 0, count: 100)
impulse[50] = 1.0
check(near(LoudnessMeter.truePeakDB(samples: impulse, channels: 1), 0, 0.01),
      "满幅单点 = 0 dBFS")

var halfImpulse = [Float](repeating: 0, count: 100)
halfImpulse[50] = 0.5
check(near(LoudnessMeter.truePeakDB(samples: halfImpulse, channels: 1), -6.02, 0.02),
      "半幅单点 = −6.02 dBFS")

// 12 kHz + 45° 相位：采样点全落在 ±0.707，真峰是 1.0
let offGrid = sine(sampleRate: 48000, seconds: 0.2, amplitude: 1.0,
                   frequency: 12000, phase: .pi / 4, channels: 1)
let samplePeak = offGrid.map { abs(Double($0)) }.max() ?? 0
let truePeak = LoudnessMeter.truePeakDB(samples: offGrid, channels: 1)
check(near(samplePeak, 0.7071, 0.01), "采样点峰值只有 0.707",
      String(format: "%.4f", samplePeak))
check(truePeak > -0.15, "窗 sinc 插值把真峰补回来（> −0.15 dBFS）",
      String(format: "%.2f", truePeak))
check(truePeak > 20 * log10(samplePeak) + 1.0, "真峰值比采样点峰值高 1 dB 以上",
      String(format: "%.2f vs %.2f", truePeak, 20 * log10(samplePeak)))

// ═══════════════════════════════════════════════════
print("\n=== 4. 增益决策 ===")
// ═══════════════════════════════════════════════════

let quiet = LoudnessMeter.Result(integrated: -18, truePeak: -20, gatedBlocks: 10, totalBlocks: 10)
let a = LoudnessMeter.gain(measured: quiet, target: -14)
check(near(a.gain, 4, 0.001), "−18 → −14 要 +4 dB", String(format: "%.2f", a.gain))
check(!a.limitedByPeak, "峰值有余量时不限")

let hot = LoudnessMeter.Result(integrated: -18, truePeak: -1.5, gatedBlocks: 10, totalBlocks: 10)
let b = LoudnessMeter.gain(measured: hot, target: -14)
check(near(b.gain, 0.5, 0.001), "峰值只允许 +0.5 dB", String(format: "%.2f", b.gain))
check(b.limitedByPeak, "被峰值卡住要报告")

let already = LoudnessMeter.Result(integrated: -12, truePeak: -2, gatedBlocks: 10, totalBlocks: 10)
let c = LoudnessMeter.gain(measured: already, target: -14)
check(near(c.gain, -2, 0.001), "太响要衰减", String(format: "%.2f", c.gain))

let silentDecision = LoudnessMeter.gain(measured: silentResult, target: -14)
check(near(silentDecision.gain, 0, 0.001), "静音不增益")

// ═══════════════════════════════════════════════════
print("\n=== 5. 增益落地与限幅 ===")
// ═══════════════════════════════════════════════════

var small: [Float] = [0.1, -0.1, 0.05]
let smallClipped = LoudnessMeter.applyGain(&small, gainDB: 6)
check(near(Double(small[0]), 0.1995, 0.002), "小信号 +6 dB 正常放大",
      String(format: "%.4f", small[0]))
check(smallClipped == 0, "没触发限幅")

var loud: [Float] = [0.5, -0.5]
let loudClipped = LoudnessMeter.applyGain(&loud, gainDB: 6)
let ceiling = pow(10, -1.0 / 20)
check(abs(Double(loud[0])) <= ceiling + 1e-5, "+6 dB 后不超 −1 dBFS 天花板",
      String(format: "%.4f ≤ %.4f", abs(Double(loud[0])), ceiling))
check(loudClipped > 0, "报告削掉的样本数", "\(loudClipped)")

// 膝点附近应该是平滑的，不是硬切
var knee: [Float] = [0.5, -0.5]
LoudnessMeter.applyGain(&knee, gainDB: 0)
check(abs(Double(knee[0]) - 0.5) < 1e-6 && abs(Double(knee[1]) + 0.5) < 1e-6,
      "膝点以下原样通过")

// 膝点与天花板之间是平滑压缩，不是硬切
var kneeSoft: [Float] = [0.86]
LoudnessMeter.applyGain(&kneeSoft, gainDB: 0)
check(Double(kneeSoft[0]) > 0.80 && Double(kneeSoft[0]) < 0.86,
      "膝区内被压下来（不放大、不硬切）",
      String(format: "0.860 → %.4f", kneeSoft[0]))

// 膝点处斜率要接得上：0.750 与 0.752 的输出差应该约等于输入差
var justBelow: [Float] = [0.7490]
var justAbove: [Float] = [0.7510]
LoudnessMeter.applyGain(&justBelow, gainDB: 0)
LoudnessMeter.applyGain(&justAbove, gainDB: 0)
let slope = (Double(justAbove[0]) - Double(justBelow[0])) / (0.7510 - 0.7490)
check(slope > 0.85 && slope < 1.15, "膝点处斜率约等于 1（曲线平滑接上）",
      String(format: "%.3f", slope))

// ═══════════════════════════════════════════════════
print("\n=== 6. WAV 往返 ===")
// ═══════════════════════════════════════════════════

let wavURL = URL(fileURLWithPath: "\(root)/roundtrip.wav")
var original = [Float](repeating: 0, count: 2000 * 2)
for i in 0..<original.count {
    original[i] = Float(sin(Double(i) * 0.013)) * 0.4
}
try AudioMastering.writeWAV(samples: original, sampleRate: 48000, channels: 2, to: wavURL)

if let file = try? AVAudioFile(forReading: wavURL) {
    check(file.length == 2000, "WAV 帧数一致", "\(file.length)")
    check(Int(file.processingFormat.sampleRate) == 48000, "采样率一致")
    check(Int(file.processingFormat.channelCount) == 2, "通道数一致")
    if let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2000) {
        try? file.read(into: buffer)
        if let data = buffer.floatChannelData {
            var maxDiff = 0.0
            for i in 0..<2000 {
                maxDiff = max(maxDiff, abs(Double(data[0][i]) - Double(original[i * 2])))
                maxDiff = max(maxDiff, abs(Double(data[1][i]) - Double(original[i * 2 + 1])))
            }
            check(maxDiff < 1e-5, "样本逐个一致", String(format: "最大差 %.2e", maxDiff))
        }
    }
} else {
    check(false, "写出的 WAV 能被 AVAudioFile 打开")
}

// ═══════════════════════════════════════════════════
print("\n=== 7. 端到端：时间线 → 标准化 → 响度达标 ===")
// ═══════════════════════════════════════════════════

func makeAudioFile(path: String, seconds: Double,
                   amplitude: Double, frequency: Double = 440) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    let channels = Int(format.channelCount)
    for c in 0..<channels {
        for i in 0..<Int(frames) {
            buffer.floatChannelData![c][i] =
                Float(amplitude * sin(2 * .pi * frequency * Double(i) / 48000))
        }
    }
    try file.write(from: buffer)
    return url
}

let quietURL = try makeAudioFile(path: "\(root)/quiet.caf", seconds: 3, amplitude: 0.0316)
var audioItem = TimelineItem(type: .audio, name: "小声口播", startTime: 0,
                             duration: 3, assetURL: quietURL)

let build = try await CompositionBuilder.build(items: [audioItem],
                                               renderSize: renderSize, fps: 30)
check(build.audioMix != nil, "合成里有音量参数")

guard let before = try await AudioMastering.measure(build: build) else {
    print("  ❌ 测不出响度，后面跳过")
    exit(1)
}
check(near(before.integrated, -30.7, 1.2), "−30 dBFS 立体声素材约 −30.7 LUFS",
      String(format: "%.2f", before.integrated))
check(!before.isSilent, "不是静音")

let mastered = try await AudioMastering.mastered(build: build, target: .streaming) { _, _ in }
guard let report = mastered.report else {
    print("  ❌ 没拿到报告")
    exit(1)
}
check(report.gain > 15, "增益是正的且不小", String(format: "%+.1f dB", report.gain))
check(!report.limitedByPeak, "峰值有余量，没被限")

if let after = try await AudioMastering.measure(build: mastered.build) {
    check(near(after.integrated, -14, 0.6), "标准化后落在 −14 LUFS",
          String(format: "%.2f", after.integrated))
    check(after.truePeak <= -0.9, "真峰值没超 −1 dBFS",
          String(format: "%.2f", after.truePeak))
} else {
    check(false, "标准化后还能测出响度")
}

// 已经是目标响度时不该再动
let again = try await AudioMastering.mastered(build: mastered.build, target: .streaming) { _, _ in }
check(again.report?.gain == 0, "已在目标上时增益为 0",
      again.report.map { String(format: "%.2f", $0.gain) } ?? "nil")
check(again.tempURL == nil, "不需要改动时不写临时文件")

// 关掉目标时完全不动
let off = try await AudioMastering.mastered(build: build, target: .off) { _, _ in }
check(off.report == nil, "目标为关闭时不产生报告")
check(off.tempURL == nil, "目标为关闭时不写文件")
check(off.build.composition === build.composition, "目标为关闭时合成是同一个对象")

// ═══════════════════════════════════════════════════
print("\n=== 8. 替换音轨的结构 ===")
// ═══════════════════════════════════════════════════

let tracksAfter = mastered.build.composition.tracks(withMediaType: .audio)
check(tracksAfter.count == 1, "替换后只剩一条音频轨", "\(tracksAfter.count)")
check(mastered.build.audioMix == nil, "audioMix 已清空（增益烘进 PCM，不能再叠一次）")
check(abs(mastered.build.composition.duration.seconds - 3) < 0.1,
      "合成总时长不变",
      String(format: "%.2f", mastered.build.composition.duration.seconds))

// 两条音频叠加时也能处理
let secondURL = try makeAudioFile(path: "\(root)/second.caf", seconds: 2, amplitude: 0.02, frequency: 660)
var layered = audioItem
layered.trackLane = 1
var secondItem = TimelineItem(type: .audio, name: "第二层", startTime: 0,
                              duration: 2, assetURL: secondURL)
secondItem.trackLane = 1
let layeredBuild = try await CompositionBuilder.build(items: [audioItem, secondItem],
                                                      renderSize: renderSize, fps: 30)
let layeredMastered = try await AudioMastering.mastered(build: layeredBuild, target: .podcast) { _, _ in }
check(layeredMastered.report != nil, "两层音频也能标准化")
if let after = try await AudioMastering.measure(build: layeredMastered.build) {
    check(near(after.integrated, -16, 0.8), "两层混音也落在 −16",
          String(format: "%.2f", after.integrated))
}

// ═══════════════════════════════════════════════════
print("\n=== 9. 目标枚举与文案 ===")
// ═══════════════════════════════════════════════════

check(LoudnessTarget.allCases.count == 4, "四个选项（含关闭）")
check(LoudnessTarget.off.lufs == nil, "关闭没有目标值")
check(LoudnessTarget.streaming.lufs == -14, "网络 = −14")
check(LoudnessTarget.podcast.lufs == -16, "播客 = −16")
check(LoudnessTarget.broadcast.lufs == -23, "广播 = −23")
check(LoudnessTarget.allCases.allSatisfy { !$0.note.isEmpty }, "每项都有说明文案")

// 老项目没有 loudness 字段时按关闭处理
let legacy = """
{"resolution":"1080p","fps":30,"format":"mp4","quality":"高","fillMode":"fit"}
""".data(using: .utf8)!
if let decoded = try? JSONDecoder().decode(ExportSettings.self, from: legacy) {
    check(decoded.loudness == .off, "老项目缺字段 → 关闭")
} else {
    check(false, "老项目设置能解码")
}

// 往返
var settings = ExportSettings()
settings.loudness = .broadcast
if let data = try? JSONEncoder().encode(settings),
   let back = try? JSONDecoder().decode(ExportSettings.self, from: data) {
    check(back.loudness == .broadcast, "响度设置能存能读")
} else {
    check(false, "设置往返")
}

// 预设匹配不看响度
let preset = ExportPreset(name: "测试", resolution: .r1080p)
var withLoudness = preset.settings
withLoudness.loudness = .podcast
check(preset.matches(withLoudness), "响度不参与预设匹配")

// ═══════════════════════════════════════════════════
print("\n=== 10. 报告文案 ===")
// ═══════════════════════════════════════════════════

let sampleReport = AudioMastering.Report(measured: before, gain: 19.7,
                                         limitedByPeak: false,
                                         target: .streaming, clippedSamples: 0)
check(sampleReport.summary.contains("LUFS"), "摘要里有响度", sampleReport.summary)
check(sampleReport.summary.contains("+19.7"), "摘要里有增益", sampleReport.summary)

let limitedReport = AudioMastering.Report(measured: hot, gain: 0.5,
                                          limitedByPeak: true,
                                          target: .streaming, clippedSamples: 12)
check(limitedReport.summary.contains("峰值限制"), "被限制时摘要里说明",
      limitedReport.summary)

let silentReport = AudioMastering.Report(measured: silentResult, gain: 0,
                                         limitedByPeak: false,
                                         target: .streaming, clippedSamples: 0)
check(silentReport.summary.contains("静音"), "静音摘要", silentReport.summary)

// 清理
try? FileManager.default.removeItem(at: wavURL)
for name in ["quiet.caf", "second.caf"] {
    try? FileManager.default.removeItem(at: URL(fileURLWithPath: "\(root)/\(name)"))
}
if let temp = mastered.tempURL { try? FileManager.default.removeItem(at: temp) }
if let temp = layeredMastered.tempURL { try? FileManager.default.removeItem(at: temp) }

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
