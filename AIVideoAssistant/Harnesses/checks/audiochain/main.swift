//
//  音频链路收口：仅导出音频 / 淡入淡出 / 闪避 / 复制片段
//
//  原来是四套独立的 harness（audioexp / fade / ducksub / dup），源码在 /tmp 被清掉了。
//  这里合成一套：前三个都在验「音频从时间线走到成片」这条路，v1.50 把
//  AudioMastering 抽出 Recipe + process 正好动了这条链，必须有人看着。
//

import Foundation
import AVFoundation
import AppKit

let rate = 48000.0
let dir = "/tmp/aiva-pip/audiochain"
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

func db(_ ratio: Double) -> Double { ratio > 0 ? 20 * log10(ratio) : -200 }

func rms(_ s: [Float], from: Double, to: Double, channels: Int = 2, rate: Double = 48000) -> Double {
    let frames = s.count / channels
    let lo = max(0, min(frames, Int(from * rate)))
    let hi = max(lo, min(frames, Int(to * rate)))
    guard hi > lo else { return 0 }
    var sum = 0.0
    for i in lo..<hi { let v = Double(s[i * channels]); sum += v * v }
    return (sum / Double(hi - lo)).squareRoot()
}

func makeTone(seconds: Double, amplitude: Double, hz: Double = 300) -> [Float] {
    let frames = Int(seconds * rate)
    var out = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        let v = amplitude * sin(2 * .pi * hz * Double(i) / rate)
        out[i * 2] = Float(v); out[i * 2 + 1] = Float(v)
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
    for c in 0..<2 { for i in 0..<Int(frames) { buf.floatChannelData![c][i] = samples[i * 2] } }
    try! file.write(from: buf)
    return url
}

func readPCM(_ url: URL) async -> [Float] {
    let asset = AVURLAsset(url: url)
    guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
          let reader = try? AVAssetReader(asset: asset) else { return [] }
    let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2])
    guard reader.canAdd(out) else { return [] }
    reader.add(out); reader.startReading()
    var all: [Float] = []
    while let sb = out.copyNextSampleBuffer() {
        guard let blk = CMSampleBufferGetDataBuffer(sb) else { continue }
        let len = CMBlockBufferGetDataLength(blk)
        var p: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(blk, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &p)
        guard let p else { continue }
        let n = len / MemoryLayout<Float>.size
        p.withMemoryRebound(to: Float.self, capacity: n) {
            all.append(contentsOf: UnsafeBufferPointer(start: $0, count: n))
        }
    }
    return all
}

let base = 0.25 / 2.0.squareRoot()

// ============ 1. 仅导出音频 + 完整配方 ============

print("=== 1. 仅导出音频（带完整配方）===")
do {
    let url = writeCAF(makeTone(seconds: 6, amplitude: 0.25), name: "voice", seconds: 6)
    var item = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: 6, assetURL: url)
    item.properties.fadeIn = 0
    item.properties.fadeOut = 0

    let out = URL(fileURLWithPath: "\(dir)/only-audio.m4a")
    try? FileManager.default.removeItem(at: out)
    try await AudioExporter.export(items: [item], to: out,
                                   loudness: .streaming,
                                   denoise: .off,
                                   equalizer: EqualizerSettings(enabled: true, lowCutHz: 80),
                                   compressor: CompressorSettings(enabled: true, thresholdDB: -20, ratio: 3)) { _, _ in }

    let exists = FileManager.default.fileExists(atPath: out.path)
    let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
    check("M4A 写出来了", exists && (size ?? 0) > 1000, "\((size ?? 0) / 1024) KB")

    let pcm = await readPCM(out)
    let loudness = LoudnessMeter.measure(samples: pcm, sampleRate: rate, channels: 2)
    checkClose("整条拉到 −14 LUFS", loudness.integrated, -14, 0.7)
    checkClose("时长 6 秒", Double(pcm.count) / 2 / rate, 6, 0.2)

    // 关掉配方时不该动音频
    let plain = URL(fileURLWithPath: "\(dir)/only-audio-plain.m4a")
    try? FileManager.default.removeItem(at: plain)
    try await AudioExporter.export(items: [item], to: plain) { _, _ in }
    let plainPCM = await readPCM(plain)
    let plainLoudness = LoudnessMeter.measure(samples: plainPCM, sampleRate: rate, channels: 2)
    // 「不动音频」要拿源素材自己比，不是拿处理后的比：
    // 这段 0.25 幅度的正弦本来就 −12.8 LUFS，离 −14 只差 1.2 dB
    let sourceLoudness = LoudnessMeter.measure(samples: makeTone(seconds: 6, amplitude: 0.25),
                                               sampleRate: rate, channels: 2)
    checkClose("不开配方时电平原样", plainLoudness.integrated, sourceLoudness.integrated, 0.3)
}

// ============ 2. 淡入淡出（相邻两段）============

print("=== 2. 淡入淡出 ===")
do {
    let url = writeCAF(makeTone(seconds: 4, amplitude: 0.25), name: "tone4", seconds: 4)
    var a = TimelineItem(type: .audio, name: "A", startTime: 0, duration: 4, assetURL: url)
    a.properties.volume = 1.0
    a.properties.fadeIn = 1.0
    a.properties.fadeOut = 1.0
    var b = TimelineItem(type: .audio, name: "B", startTime: 4, duration: 4, assetURL: url)
    b.properties.volume = 1.0
    b.properties.fadeIn = 1.0
    b.properties.fadeOut = 1.0

    let out = URL(fileURLWithPath: "\(dir)/fades.m4a")
    try? FileManager.default.removeItem(at: out)
    try await AudioExporter.export(items: [a, b], to: out) { _, _ in }
    let pcm = await readPCM(out)

    checkClose("A 段起点（0.6-0.7s）约 65%", rms(pcm, from: 0.6, to: 0.7), base * 0.65, 0.02)
    checkClose("A 段中段满电平", rms(pcm, from: 1.6, to: 2.4), base, 0.006)
    // fadeOut 1 秒从 3.0 走到 4.0：3.45 秒处才降到 55%
    checkClose("A 段收尾（3.4-3.5s）约 55%", rms(pcm, from: 3.4, to: 3.5), base * 0.55, 0.02)
    check("A 段末尾降到接近 0", rms(pcm, from: 3.94, to: 3.99) < base * 0.12,
          String(format: "%.4f", rms(pcm, from: 3.94, to: 3.99)))
    // 第二段紧贴第一段：ramp 状态会被前一段渗透，这里就是钉住之后的验证点
    checkClose("B 段起点（4.6-4.7s）约 65%", rms(pcm, from: 4.6, to: 4.7), base * 0.65, 0.02)
    checkClose("B 段中段满电平", rms(pcm, from: 5.6, to: 6.4), base, 0.006)
    check("B 段没被 A 段终值拖住", rms(pcm, from: 5.6, to: 6.4) > base * 0.97)
}

// ============ 3. 闪避（按字幕时间）============

print("=== 3. 闪避（按字幕）===")
do {
    let musicURL = writeCAF(makeTone(seconds: 8, amplitude: 0.25, hz: 200), name: "music", seconds: 8)
    var music = TimelineItem(type: .audio, name: "音乐", startTime: 0, duration: 8, assetURL: musicURL)
    music.properties.fadeIn = 0
    music.properties.fadeOut = 0

    // 字幕在 2–4 秒说话
    let speech: [ClosedRange<Double>] = [2.0...4.0]
    let points = AudioDucker.envelope(speech: speech,
                                      clipStart: 0, clipEnd: 8,
                                      baseLevel: 1.0,
                                      options: .medium)
    let keys = AudioDucker.keyframes(from: points)
    music.properties.setKeyframes(keys, for: .volume)
    check("生成了包络节点", keys.count >= 4, "\(keys.count) 个")

    let out = URL(fileURLWithPath: "\(dir)/ducked.m4a")
    try? FileManager.default.removeItem(at: out)
    try await AudioExporter.export(items: [music], to: out) { _, _ in }
    let pcm = await readPCM(out)

    let quiet = rms(pcm, from: 2.6, to: 3.4)
    let loud = rms(pcm, from: 5.0, to: 7.0)
    let drop = db(quiet / loud)
    check("字幕段音乐被压下去", drop < -6, String(format: "%.1f dB", drop))
    checkClose("非字幕段还是原电平", loud, base, 0.008)
    // 5 秒处已经过了恢复时间
    check("字幕结束后恢复", rms(pcm, from: 5.0, to: 5.2) > base * 0.95)
}

// ============ 4. 复制片段 ============

print("=== 4. 复制片段 ===")
do {
    let url = writeCAF(makeTone(seconds: 3, amplitude: 0.2), name: "dup", seconds: 3)
    let a = TimelineItem(type: .audio, name: "A", startTime: 0, duration: 3, assetURL: url)
    let b = TimelineItem(type: .audio, name: "B", startTime: 3, duration: 3, assetURL: url)

    await MainActor.run {
        let state = AppState.shared
        state.timeline = [a, b]
        state.select(a.id, additive: false)
        let made = state.duplicateSelection()
        check("复制了一份", made == 1, "\(made)")
        check("时间线变成 3 条", state.timeline.count == 3, "\(state.timeline.count)")

        let fresh = state.timeline.filter { $0.id != a.id && $0.id != b.id }
        check("新片段是新 id", fresh.count == 1 && fresh[0].id != a.id)
        if let copy = fresh.first {
            check("落在原片段之后", copy.startTime >= a.endTime - 0.001,
                  String(format: "%.2f", copy.startTime))
            check("时长没变", abs(copy.duration - a.duration) < 0.001)
            check("新片段被选中", state.selectedItemIDs.contains(copy.id))
        }
        check("没有重叠",
              state.timeline.allSatisfy { one in
                  state.timeline.filter { $0.id != one.id }.allSatisfy { other in
                      !(one.startTime < other.endTime - 0.001 && one.endTime > other.startTime + 0.001)
                  }
              })
        state.timeline = []
    }
}

print("\n结果：\(total - fails) 通过 / \(fails) 失败")
exit(fails == 0 ? 0 : 1)
