//
//  音频前处理试听：链路复用 + 分段渲染 + 端到端
//

import Foundation
import AVFoundation
import AppKit

let rate = 48000.0
let dir = "/tmp/aiva-pip/audition"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

var fails = 0
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("  \(ok ? "✅" : "❌") \(label)\(detail.isEmpty ? "" : " · \(detail)")")
}

func checkClose(_ label: String, _ actual: Double, _ expected: Double, _ tol: Double) {
    total += 1
    let ok = abs(actual - expected) <= tol
    if !ok { fails += 1 }
    print(String(format: "  %@ %@ 实测 %.3f · 期望 %.3f ±%.3f", ok ? "✅" : "❌", label, actual, expected, tol))
}

func db(_ ratio: Double) -> Double {
    ratio > 0 ? 20 * log10(ratio) : -200
}

func rms(_ s: [Float], from: Double, to: Double, channels: Int = 2, rate: Double = 48000) -> Double {
    let frames = s.count / channels
    let lo = max(0, min(frames, Int(from * rate)))
    let hi = max(lo, min(frames, Int(to * rate)))
    guard hi > lo else { return 0 }
    var sum = 0.0
    for i in lo..<hi { let v = Double(s[i * channels]); sum += v * v }
    return (sum / Double(hi - lo)).squareRoot()
}

// MARK: - 造素材

/// 0.5 秒响 / 0.5 秒停的「口播」，底下垫一层宽带噪声
func makeVoice(seconds: Double, toneAmplitude: Double, noiseAmplitude: Double) -> [Float] {
    let frames = Int(seconds * rate)
    var out = [Float](repeating: 0, count: frames * 2)
    var seed: UInt64 = 0x9E3779B97F4A7C15
    for i in 0..<frames {
        let t = Double(i) / rate
        let on = (t.truncatingRemainder(dividingBy: 1.0) < 0.5)
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let noise = (Double(seed >> 11) / Double(1 << 53) * 2 - 1) * noiseAmplitude
        let value = (on ? toneAmplitude * sin(2 * .pi * 300 * t) : 0) + noise
        out[i * 2] = Float(value)
        out[i * 2 + 1] = Float(value)
    }
    return out
}

func writeCAF(_ samples: [Float], name: String, seconds: Double) -> URL {
    let url = URL(fileURLWithPath: "\(dir)/\(name).caf")
    try? FileManager.default.removeItem(at: url)
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try! AVAudioFile(forWriting: url, settings: fmt.settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
    buf.frameLength = frames
    for c in 0..<2 {
        for i in 0..<Int(frames) { buf.floatChannelData![c][i] = samples[i * 2] }
    }
    try! file.write(from: buf)
    return url
}

func readWAV(_ url: URL) -> (samples: [Float], rate: Double, channels: Int)? {
    guard let file = try? AVAudioFile(forReading: url) else { return nil }
    let fmt = file.processingFormat
    let frames = AVAudioFrameCount(file.length)
    guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return nil }
    guard (try? file.read(into: buf)) != nil else { return nil }
    let channels = Int(fmt.channelCount)
    var out = [Float](repeating: 0, count: Int(buf.frameLength) * channels)
    for c in 0..<channels {
        guard let data = buf.floatChannelData?[c] else { continue }
        for i in 0..<Int(buf.frameLength) { out[i * channels + c] = data[i] }
    }
    return (out, fmt.sampleRate, channels)
}

// ============ 1. 配方开关 ============

print("=== 1. 配方全关 ===")
do {
    var samples = makeVoice(seconds: 2, toneAmplitude: 0.3, noiseAmplitude: 0.004)
    let before = samples
    let outcome = await AudioMastering.process(&samples, sampleRate: rate, channels: 2,
                                               recipe: AudioMastering.Recipe())
    check("全关返回 nil", outcome == nil)
    check("样本一个字节都没动", samples == before)
}

// ============ 2. 响度标准化 ============

print("=== 2. 响度标准化 ===")
do {
    var samples = makeVoice(seconds: 6, toneAmplitude: 0.12, noiseAmplitude: 0.002)
    let before = LoudnessMeter.measure(samples: samples, sampleRate: rate, channels: 2)
    var recipe = AudioMastering.Recipe()
    recipe.target = .streaming
    let outcome = await AudioMastering.process(&samples, sampleRate: rate, channels: 2, recipe: recipe)
    let after = LoudnessMeter.measure(samples: samples, sampleRate: rate, channels: 2)
    print(String(format: "     前 %.2f LUFS → 后 %.2f LUFS · 增益 %+.2f dB",
                 before.integrated, after.integrated, outcome?.report.gain ?? 0))
    checkClose("拉到 −14 LUFS", after.integrated, -14, 0.6)
    check("报告里的增益和实测一致",
          abs((outcome?.report.gain ?? 0) - (after.integrated - before.integrated)) < 0.5,
          String(format: "%+.2f vs %+.2f", outcome?.report.gain ?? 0, after.integrated - before.integrated))
    check("changed 为真", outcome?.changed == true)

    // 已经在对上目标：再跑一次应该什么都不做
    let again = await AudioMastering.process(&samples, sampleRate: rate, channels: 2, recipe: recipe)
    check("已经够响时 changed 为假", again?.changed == false,
          String(format: "增益 %+.2f dB", again?.report.gain ?? 0))
}

// ============ 3. 低切 ============

print("=== 3. 低切 80 Hz ===")
do {
    func tone(_ hz: Double, amplitude: Double = 0.2) -> [Float] {
        let frames = Int(4 * rate)
        var out = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let v = amplitude * sin(2 * .pi * hz * Double(i) / rate)
            out[i * 2] = Float(v); out[i * 2 + 1] = Float(v)
        }
        return out
    }
    var low = tone(60)
    var mid = tone(1000)
    var recipe = AudioMastering.Recipe()
    recipe.equalizer = EqualizerSettings(enabled: true, lowCutHz: 80)
    let lowBefore = rms(low, from: 0.2, to: 3.8)
    let midBefore = rms(mid, from: 0.2, to: 3.8)
    _ = await AudioMastering.process(&low, sampleRate: rate, channels: 2, recipe: recipe)
    _ = await AudioMastering.process(&mid, sampleRate: rate, channels: 2, recipe: recipe)
    let lowDrop = db(rms(low, from: 0.2, to: 3.8) / lowBefore)
    let midDrop = db(rms(mid, from: 0.2, to: 3.8) / midBefore)
    // 80 Hz 二阶 Butterworth 高通在 60 Hz 的解析解是 −6.19 dB，不是「切得很狠」
    check("60 Hz 被压低", abs(lowDrop + 6.19) < 0.6, String(format: "%.1f dB (解析 −6.19)", lowDrop))
    check("1 kHz 基本不动", abs(midDrop) < 1.0, String(format: "%.1f dB", midDrop))
}

// ============ 4. 降噪 ============

print("=== 4. 降噪 ===")
do {
    var clean = makeVoice(seconds: 8, toneAmplitude: 0.3, noiseAmplitude: 0.004)
    var noisy = clean
    var recipe = AudioMastering.Recipe()
    recipe.denoise = .strong
    let gapBefore = rms(noisy, from: 2.5, to: 3.0)
    let voiceBefore = rms(noisy, from: 2.0, to: 2.5)
    let outcome = await AudioMastering.process(&noisy, sampleRate: rate, channels: 2, recipe: recipe)
    let gapAfter = rms(noisy, from: 2.5, to: 3.0)
    let voiceAfter = rms(noisy, from: 2.0, to: 2.5)
    let gapDrop = db(gapAfter / gapBefore)
    let voiceDrop = db(voiceAfter / voiceBefore)
    print(String(format: "     间隙 %.5f → %.5f (%.1f dB) · 语音 %.4f → %.4f (%.1f dB)",
                 gapBefore, gapAfter, gapDrop, voiceBefore, voiceAfter, voiceDrop))
    check("间隙底噪明显下降", gapDrop < -6, String(format: "%.1f dB", gapDrop))
    check("语音段没被削平", voiceDrop > -4, String(format: "%.1f dB", voiceDrop))
    check("报告里有降噪结果", outcome?.report.denoise != nil)
    _ = clean
}

// ============ 5. 分段渲染 ============

print("=== 5. renderPCM 的 timeRange ===")
do {
    // 前 4 秒静音、后 4 秒正弦：读哪一段一目了然
    var samples = [Float](repeating: 0, count: Int(8 * rate) * 2)
    for i in Int(4 * rate)..<Int(8 * rate) {
        let v = 0.3 * sin(2 * .pi * 500 * Double(i) / rate)
        samples[i * 2] = Float(v); samples[i * 2 + 1] = Float(v)
    }
    let url = writeCAF(samples, name: "halves", seconds: 8)

    let items = [TimelineItem(type: .audio, name: "halves", startTime: 0, duration: 8, assetURL: url)]
    let settings = ExportSettings(resolution: .r720p)
    let build = try await CompositionBuilder.build(items: items,
                                                   renderSize: settings.resolution.size,
                                                   fps: settings.fps,
                                                   fillMode: settings.fillMode)

    let front = try await AudioMastering.renderPCM(composition: build.composition,
                                                   audioMix: build.audioMix,
                                                   timeRange: CMTimeRange(start: .zero,
                                                                          duration: CompositionBuilder.cmt(4)))
    let back = try await AudioMastering.renderPCM(composition: build.composition,
                                                  audioMix: build.audioMix,
                                                  timeRange: CMTimeRange(start: CompositionBuilder.cmt(4),
                                                                         duration: CompositionBuilder.cmt(4)))
    let frontRMS = front.map { rms($0.samples, from: 0.2, to: 3.8) } ?? -1
    let backRMS = back.map { rms($0.samples, from: 0.2, to: 3.8) } ?? -1
    check("前段读到的是静音", frontRMS >= 0 && frontRMS < 0.001, String(format: "%.5f", frontRMS))
    check("后段读到的是正弦", backRMS > 0.15, String(format: "%.4f", backRMS))
    check("读出来的长度就是 4 秒",
          abs(Double(front?.samples.count ?? 0) / 2 / rate - 4) < 0.05,
          String(format: "%.3f 秒", Double(front?.samples.count ?? 0) / 2 / rate))
}

// ============ 6. AudioAudition 端到端 ============

print("=== 6. AudioAudition 端到端 ===")
do {
    let voiceSamples = makeVoice(seconds: 12, toneAmplitude: 0.3, noiseAmplitude: 0.004)
    let voiceURL = writeCAF(voiceSamples, name: "voice12", seconds: 12)
    let items = [TimelineItem(type: .audio, name: "口播", startTime: 0, duration: 12, assetURL: voiceURL)]

    var plain = ExportSettings(resolution: .r720p)
    plain.loudness = .off; plain.denoise = .off
    let clip = await AudioAudition.render(items: items, settings: plain, start: 0)
    check("渲染出 8 秒", clip != nil, clip.map { String(format: "%.2f 秒", $0.duration) } ?? "nil")
    if let clip {
        checkClose("时长约 8 秒", clip.duration, 8, 0.1)
        if let pcm = readWAV(clip.url) {
            check("读回来是立体声 48k", pcm.channels == 2 && abs(pcm.rate - 48000) < 1,
                  "\(pcm.channels)ch \(Int(pcm.rate))Hz")
        } else {
            check("读回 WAV", false)
        }
        try? FileManager.default.removeItem(at: clip.url)
    }

    let later = await AudioAudition.render(items: items, settings: plain, start: 6)
    checkClose("播放头 6 秒时只剩 6 秒", later?.duration ?? 0, 6, 0.15)
    later.map { try? FileManager.default.removeItem(at: $0.url) }

    let nearEnd = await AudioAudition.render(items: items, settings: plain, start: 11.6)
    check("播放头贴片尾时往前退到 1 秒", (nearEnd?.duration ?? 0) > 0.8 && (nearEnd?.duration ?? 0) < 1.3,
          String(format: "%.2f 秒", nearEnd?.duration ?? 0))
    nearEnd.map { try? FileManager.default.removeItem(at: $0.url) }

    // 带降噪：间隙底噪应该更低
    var denoised = plain
    denoised.denoise = .strong
    let before = await AudioAudition.render(items: items, settings: plain, start: 0)
    let after = await AudioAudition.render(items: items, settings: denoised, start: 0)
    if let b = before, let a = after,
       let bp = readWAV(b.url), let ap = readWAV(a.url) {
        let bGap = rms(bp.samples, from: 2.5, to: 3.0)
        let aGap = rms(ap.samples, from: 2.5, to: 3.0)
        check("带降噪时试听里间隙更安静", db(aGap / bGap) < -6,
              String(format: "%.1f dB", db(aGap / bGap)))
        try? FileManager.default.removeItem(at: b.url)
        try? FileManager.default.removeItem(at: a.url)
    } else {
        check("带配方的试听能渲染出来", false)
    }

    // 没有音频
    let videoOnly = TimelineItem(type: .video, name: "空画面", startTime: 0, duration: 4)
    let empty = await AudioAudition.render(items: [videoOnly], settings: plain, start: 0)
    check("没有音频时返回 nil", empty == nil)
}

// ============ 7. AppState 的状态机 ============

print("=== 7. AppState 状态机 ===")
do {
    let voiceSamples = makeVoice(seconds: 12, toneAmplitude: 0.3, noiseAmplitude: 0.004)
    let voiceURL = writeCAF(voiceSamples, name: "state12", seconds: 12)

    await MainActor.run {
        let state = AppState.shared
        var item = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: 12, assetURL: voiceURL)
        item.properties.fadeIn = 0
        item.properties.fadeOut = 0
        state.timeline = [item]
        state.updateExportSettings {
            $0.loudness = .off
            $0.denoise = .off
            $0.equalizer = EqualizerSettings()
            $0.compressor = CompressorSettings()
        }
        state.currentTime = 0
        state.auditionAudioRecipe()
        check("点下去立刻进 rendering", state.auditionState == .rendering)
    }

    var state = AppState.AuditionState.rendering
    var rounds = 0
    while rounds < 400 {
        try? await Task.sleep(nanoseconds: 50_000_000)
        state = await MainActor.run { AppState.shared.auditionState }
        if state != .rendering { break }
        rounds += 1
    }
    if case .playing = state {
        check("渲染完自动开播", true, "\(rounds) 轮")
    } else {
        check("渲染完自动开播", false, "状态 \(state)")
    }

    let duration = await MainActor.run { AppState.shared.auditionDuration }
    checkClose("试听时长 8 秒", duration, 8, 0.2)

    // 再点一次就是停止
    await MainActor.run { AppState.shared.auditionAudioRecipe() }
    let stopped = await MainActor.run { AppState.shared.auditionState }
    check("再点一次停掉", stopped == .idle, "状态 \(stopped)")
    let leftover = await MainActor.run { AppState.shared.auditionDuration }
    check("停止后时长清零", leftover == 0)
}

print("\n结果：\(total - fails) 通过 / \(fails) 失败")
exit(fails == 0 ? 0 : 1)
