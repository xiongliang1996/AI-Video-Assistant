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
func db(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -200 }

let tmp = "/tmp/aiva-pip/cliploudness"
try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)

func sample(_ name: String, lufs: Double, volume: Double = 1.0,
            envelope: Bool = false, video: Bool = false,
            peak: Double = -.infinity) -> ClipLoudness.Sample {
    ClipLoudness.Sample(itemID: UUID(), name: name, integrated: lufs,
                        currentVolume: volume, hasEnvelope: envelope, isVideo: video,
                        peakDBFS: peak)
}

// ─────────────────────────────────────────────
print("\n【1】对齐到最响的片段")
// ─────────────────────────────────────────────
do {
    let samples = [sample("A", lufs: -18), sample("B", lufs: -24), sample("C", lufs: -30)]
    let plan = ClipLoudness.plan(samples: samples, target: .loudest)
    check(plan.count == 3, "三个方案", "\(plan.count)")
    check(near(plan[0].gainDB, 0, 0.01), "最响的增益为 0", "\(plan[0].gainDB)")
    check(near(plan[1].gainDB, 6, 0.01), "差 6 dB 补 6 dB", "\(plan[1].gainDB)")
    check(near(plan[2].gainDB, 12, 0.01), "差 12 dB 补 12 dB", "\(plan[2].gainDB)")
    check(near(plan[2].newVolume, 4.0, 0.01) == false, "12 dB 会让音量超上限")
    check(plan[2].isClamped, "标记为顶到上限")
    check(near(plan[2].newVolume, 2.0, 0.001), "音量夹到 2.0", "\(plan[2].newVolume)")
    // 12 dB 想要 4.0，实际只能到 2.0，少提 6 dB
    check(near(plan[2].lostDB, 6.02, 0.1), "少提的量算得出来", "\(plan[2].lostDB)")
}

// ─────────────────────────────────────────────
print("\n【2】固定目标")
// ─────────────────────────────────────────────
do {
    let samples = [sample("A", lufs: -18), sample("B", lufs: -24)]
    let plan = ClipLoudness.plan(samples: samples, target: .fixed(-16))
    check(near(plan[0].gainDB, 2, 0.01), "−18 → −16 补 2 dB", "\(plan[0].gainDB)")
    check(near(plan[1].gainDB, 8, 0.01), "−24 → −16 补 8 dB", "\(plan[1].gainDB)")
    check(!plan[0].isClamped, "2 dB 不顶上限")

    // 反过来：已经比目标响，要压下去
    let loud = [sample("C", lufs: -10)]
    let down = ClipLoudness.plan(samples: loud, target: .fixed(-16))
    check(near(down[0].gainDB, -6, 0.01), "−10 → −16 压 6 dB", "\(down[0].gainDB)")
    check(near(down[0].newVolume, 0.501, 0.01), "音量降到约 50%", "\(down[0].newVolume)")
}

// ─────────────────────────────────────────────
print("\n【3】边界")
// ─────────────────────────────────────────────
do {
    check(ClipLoudness.plan(samples: [], target: .loudest).isEmpty, "空数组返回空")

    // 静音片段留一行（让用户看见「它在这儿，只是没声音」），但不参与对齐
    let withSilent = [sample("响", lufs: -20), sample("静音", lufs: -.infinity)]
    let plan = ClipLoudness.plan(samples: withSilent, target: .loudest)
    check(plan.count == 2, "静音片段也占一行", "\(plan.count)")
    check(plan.filter(\.isSilent).count == 1, "其中一行标成静音")
    check(ClipLoudness.applicable(plan).count == 1, "应用时只动有声音的那行")
    if let quiet = plan.first(where: { $0.name == "静音" }) {
        check(quiet.gainDB == 0 && quiet.lostDB == 0, "静音行增益为 0")
        check(!quiet.isClamped, "静音行不算顶上限")
    } else {
        check(false, "找到静音那行")
    }

    // 全静音：仍然列出，但没有可应用的
    let allSilent = ClipLoudness.plan(samples: [sample("静", lufs: -.infinity)], target: .loudest)
    check(allSilent.count == 1, "全静音也列出片段", "\(allSilent.count)")
    check(ClipLoudness.applicable(allSilent).isEmpty, "全静音没有可应用的")

    // 增益上限 24 dB
    let veryQuiet = [sample("很轻", lufs: -70), sample("正常", lufs: -10)]
    let capped = ClipLoudness.plan(samples: veryQuiet, target: .loudest)
    if let quiet = capped.first(where: { $0.name == "很轻" }) {
        check(near(quiet.gainDB, ClipLoudness.gainCeilingDB, 0.01), "增益封顶 24 dB",
              "\(quiet.gainDB)")
    } else {
        check(false, "找到很轻那条")
    }
}

// ─────────────────────────────────────────────
print("\n【3b】视频片段自带的声音")
// ─────────────────────────────────────────────
do {
    // 视频和音频走同一套规划，只多一个 isVideo 标记
    let mixed = [sample("画面", lufs: -20, video: true),
                 sample("录音", lufs: -26)]
    let plan = ClipLoudness.plan(samples: mixed, target: .loudest)
    check(plan.count == 2, "视频片段也进方案", "\(plan.count)")
    if let video = plan.first(where: { $0.name == "画面" }) {
        check(video.isVideo, "isVideo 透传")
        check(near(video.gainDB, 0, 0.01), "最响的是视频，增益 0")
    } else {
        check(false, "找到画面那行")
    }
    if let audio = plan.first(where: { $0.name == "录音" }) {
        check(!audio.isVideo, "音频行不标 isVideo")
        check(near(audio.gainDB, 6, 0.01), "音频补 6 dB", "\(audio.gainDB)")
    } else {
        check(false, "找到录音那行")
    }

    // 没有音轨的视频 → 静音行，标记保留
    let silentVideo = ClipLoudness.plan(samples: [sample("无声画面", lufs: -.infinity, video: true),
                                                 sample("录音", lufs: -26)],
                                       target: .loudest)
    if let v = silentVideo.first(where: { $0.name == "无声画面" }) {
        check(v.isSilent && v.isVideo, "没音轨的视频是静音行且仍标视频")
        check(ClipLoudness.applicable(silentVideo).count == 1, "只对录音生效")
    } else {
        check(false, "找到无声画面那行")
    }

    // 静音方案落到片段上是 no-op
    var item = TimelineItem(type: .video, name: "无声", startTime: 0, duration: 2,
                            assetURL: URL(fileURLWithPath: "\(tmp)/silent.mov"))
    item.properties.volume = 0.7
    let noop = ClipLoudness.Plan(itemID: item.id, name: "无声", integrated: -.infinity,
                                 gainDB: 0, newVolume: 0.7, lostDB: 0,
                                 hasEnvelope: false, isVideo: true)
    ClipLoudness.apply(noop, to: &item)
    check(near(item.properties.volume, 0.7, 0.001), "静音方案不改音量",
          "\(item.properties.volume)")
}

// ─────────────────────────────────────────────
print("\n【3c】提完的峰值预测")
// ─────────────────────────────────────────────
do {
    // 峰值跟着实际增益走
    let plan = ClipLoudness.plan(samples: [sample("A", lufs: -20, peak: -6),
                                           sample("B", lufs: -23, peak: -9)],
                                target: .loudest)
    if let b = plan.first(where: { $0.name == "B" }) {
        check(near(b.peakDBFS, -9, 0.01), "源峰值透传", "\(b.peakDBFS)")
        check(near(b.predictedPeakDBFS, -6, 0.02), "补 3 dB 后峰值 −9 → −6",
              "\(b.predictedPeakDBFS)")
        check(!b.exceedsPeak, "−6 dBFS 不触发削波警告")
    } else {
        check(false, "找到 B")
    }

    // 提穿了就要报警（音量给低一点，别让 200% 上限先把增益截掉）
    // −12 + 16 = +4 dBFS，比 −1 dBFS 的余量高出 5 dB
    let hot = ClipLoudness.plan(samples: [sample("响", lufs: -10, peak: -6),
                                          sample("轻", lufs: -26, volume: 0.3, peak: -12)],
                                target: .loudest)
    if let quiet = hot.first(where: { $0.name == "轻" }) {
        check(near(quiet.gainDB, 16, 0.01), "想要 16 dB", "\(quiet.gainDB)")
        check(near(quiet.predictedPeakDBFS, 4, 0.02), "补 16 dB 后 −12 → +4",
              "\(quiet.predictedPeakDBFS)")
        check(quiet.exceedsPeak, "+4 dBFS 顶穿 −1，报警")
    } else {
        check(false, "找到「轻」")
    }

    // 差一点点不报：−20 + 16 = −4，还有 3 dB 余量
    let safe = ClipLoudness.plan(samples: [sample("响", lufs: -10, peak: -6),
                                           sample("轻", lufs: -26, volume: 0.3, peak: -20)],
                                 target: .loudest)
    if let q = safe.first(where: { $0.name == "轻" }) {
        check(!q.exceedsPeak, "−4 dBFS 还有余量，不报",
              String(format: "%.1f", q.predictedPeakDBFS))
    } else {
        check(false, "找到「轻」（安全组）")
    }

    // 关键：增益被 200% 音量上限截掉时，峰值要按**实际**增益算，
    // 不能按「想要的增益」算，否则会误报
    let capped = ClipLoudness.plan(samples: [sample("很响", lufs: -8, peak: -4),
                                             sample("很轻", lufs: -20, peak: -10)],
                                   target: .loudest)
    if let q = capped.first(where: { $0.name == "很轻" }) {
        check(near(q.gainDB, 12, 0.01), "想要 12 dB", "\(q.gainDB)")
        check(near(q.lostDB, 5.98, 0.1), "被上限截掉约 6 dB", "\(q.lostDB)")
        // 实际只涨 6.02 dB：−10 + 6.02 = −3.98
        check(near(q.predictedPeakDBFS, -3.98, 0.05), "峰值按实际增益算",
              "\(q.predictedPeakDBFS)")
        check(!q.exceedsPeak, "按想要的 12 dB 算会误报，按实际算不该报")
    } else {
        check(false, "找到「很轻」")
    }

    // 静音片段没有峰值
    let silent = ClipLoudness.plan(samples: [sample("静", lufs: -.infinity),
                                             sample("正常", lufs: -20, peak: -6)],
                                   target: .loudest)
    if let s = silent.first(where: { $0.name == "静" }) {
        check(!s.exceedsPeak, "静音片段不报削波")
        check(!s.predictedPeakDBFS.isFinite, "静音片段峰值不是有限值")
    } else {
        check(false, "找到静音那行")
    }

    // 文案
    check(ClipLoudness.peakText(-1.2) == "−1.2", "负峰值用 U+2212", ClipLoudness.peakText(-1.2))
    check(ClipLoudness.peakText(0.4) == "0.4", "正峰值不带 +", ClipLoudness.peakText(0.4))
    check(ClipLoudness.peakText(-.infinity) == "—", "没测到显示 —")
}

// ─────────────────────────────────────────────
print("\n【4】应用到片段")
// ─────────────────────────────────────────────
do {
    // 无包络：直接改 volume
    var item = TimelineItem(type: .audio, name: "A", startTime: 0, duration: 2,
                            assetURL: URL(fileURLWithPath: "\(tmp)/a.caf"))
    item.properties.volume = 0.5
    let plan = ClipLoudness.Plan(itemID: item.id, name: "A", integrated: -20,
                                 gainDB: 6, newVolume: 1.0, lostDB: 0, hasEnvelope: false)
    ClipLoudness.apply(plan, to: &item)
    check(near(item.properties.volume, 1.0, 0.001), "无包络时改基础音量",
          "\(item.properties.volume)")

    // 有包络：整组关键帧按比例缩放
    var keyed = TimelineItem(type: .audio, name: "B", startTime: 0, duration: 2,
                             assetURL: URL(fileURLWithPath: "\(tmp)/b.caf"))
    keyed.properties.volume = 0.5
    keyed.properties.setKeyframes([
        Keyframe(time: 0, value: 0.5),
        Keyframe(time: 1, value: 0.25),
        Keyframe(time: 2, value: 0.5)
    ], for: .volume)
    let plan2 = ClipLoudness.Plan(itemID: keyed.id, name: "B", integrated: -20,
                                  gainDB: 6, newVolume: 1.0, lostDB: 0, hasEnvelope: true)
    ClipLoudness.apply(plan2, to: &keyed)
    let scaled = keyed.properties.keyframes(for: .volume)
    check(scaled.count == 3, "关键帧数量不变", "\(scaled.count)")
    check(near(scaled[0].value, 1.0, 0.001), "起点 0.5 → 1.0", "\(scaled[0].value)")
    check(near(scaled[1].value, 0.5, 0.001), "中间 0.25 → 0.5", "\(scaled[1].value)")
    check(near(keyed.properties.volume, 1.0, 0.001), "基础音量也跟上", "\(keyed.properties.volume)")

    // 缩放后超过上限的要夹住
    var hot = TimelineItem(type: .audio, name: "C", startTime: 0, duration: 2,
                           assetURL: URL(fileURLWithPath: "\(tmp)/c.caf"))
    hot.properties.volume = 1.0
    hot.properties.setKeyframes([
        Keyframe(time: 0, value: 1.0),
        Keyframe(time: 1, value: 2.0)
    ], for: .volume)
    let plan3 = ClipLoudness.Plan(itemID: hot.id, name: "C", integrated: -20,
                                  gainDB: 6, newVolume: 2.0, lostDB: 0, hasEnvelope: true)
    ClipLoudness.apply(plan3, to: &hot)
    let hotPoints = hot.properties.keyframes(for: .volume)
    check(near(hotPoints[0].value, 2.0, 0.001), "1.0 × 2 = 2.0", "\(hotPoints[0].value)")
    check(near(hotPoints[1].value, 2.0, 0.001), "2.0 × 2 夹到 2.0", "\(hotPoints[1].value)")
}

// ─────────────────────────────────────────────
print("\n【5】文案")
// ─────────────────────────────────────────────
do {
    check(ClipLoudness.loudnessText(-16.34) == "-16.3 LUFS", "响度文案",
          ClipLoudness.loudnessText(-16.34))
    check(ClipLoudness.loudnessText(-.infinity) == "静音", "静音文案")
    check(ClipLoudness.gainText(3.24) == "+3.2 dB", "正增益带 +", ClipLoudness.gainText(3.24))
    check(ClipLoudness.gainText(-4.81) == "−4.8 dB", "负增益用 U+2212", ClipLoudness.gainText(-4.81))
    check(ClipLoudness.gainText(0) == "0.0 dB", "零增益不带符号", ClipLoudness.gainText(0))
}

// ─────────────────────────────────────────────
print("\n【6】测量区间")
// ─────────────────────────────────────────────
var finished = false

Task { @MainActor in
    defer { finished = true }

    // 前 2 秒 0.5 幅度、后 2 秒 0.1 幅度
    let splitURL = URL(fileURLWithPath: "\(tmp)/split.caf")
    try? FileManager.default.removeItem(at: splitURL)
    do {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let file = try AVAudioFile(forWriting: splitURL, settings: fmt.settings)
        let frames = 4 * 48000
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for c in 0..<2 {
            for i in 0..<frames {
                let amp = Double(i) < 2 * 48000 ? 0.5 : 0.1
                buf.floatChannelData![c][i] = Float(amp * sin(2 * .pi * 1000 * Double(i) / 48000))
            }
        }
        try file.write(from: buf)
    } catch {
        check(false, "生成测试音频：\(error.localizedDescription)")
    }

    let first = await ClipLoudness.measure(url: splitURL, sourceStart: 0, sourceDuration: 2)
    let second = await ClipLoudness.measure(url: splitURL, sourceStart: 2, sourceDuration: 2)
    check(first != nil && second != nil, "两段都测出来了")
    if let a = first, let b = second {
        let diff = a.integrated - b.integrated
        print(String(format: "     前段 %.1f LUFS · 后段 %.1f LUFS · 差 %.1f LU",
                     a.integrated, b.integrated, diff))
        // 0.5 vs 0.1 = 20*log10(5) = 14.0 dB
        check(near(diff, 14.0, 1.0), "区间测量只读指定的那一段",
              String(format: "%.1f LU", diff))
    }

    // 太短不给测
    let tiny = await ClipLoudness.measure(url: splitURL, sourceStart: 0, sourceDuration: 0.01)
    check(tiny == nil, "短于 50 ms 返回 nil")

    // 越界不崩
    let beyond = await ClipLoudness.measure(url: splitURL, sourceStart: 99, sourceDuration: 2)
    check(beyond == nil || (beyond?.isSilent ?? true), "越界读到空 / 静音")

    print("\n结果：\(passed) 通过 / \(failed) 失败")
    if failed > 0 { exit(1) }
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
