//
//  v1.27.0 音乐自动闪避：包络断言 + 真导出读回音频电平
//

import Foundation
import AVFoundation
import AppKit

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if condition { passed += 1 }
    else {
        failed += 1
        let extra = detail()
        print("  ✗ \(name)\(extra.isEmpty ? "" : "  — \(extra)")")
    }
}

func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.01) -> Bool {
    abs(a - b) <= tolerance
}

let dir = "/tmp/aiva-pip/duck"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

// MARK: - 造音频

/// bursts 为空表示全程发声；否则只在给定区间发声
func makeTone(path: String,
              seconds: Double,
              amplitude: Double,
              freq: Double,
              bursts: [(Double, Double)] = []) -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let rate = 44100.0
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let file = try! AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    let data = buffer.floatChannelData![0]
    for index in 0..<Int(frames) {
        let t = Double(index) / rate
        let active = bursts.isEmpty || bursts.contains { t >= $0.0 && t < $0.1 }
        data[index] = active ? Float(amplitude * sin(2 * .pi * freq * t)) : 0
    }
    try! file.write(from: buffer)
    return url
}

// MARK: - 读回音频

struct AudioTrackData {
    var samples: [Float]
    var rate: Double
    var channels: Int

    /// [time, time+window) 的 RMS
    func rms(at time: Double, window: Double) -> Double? {
        let start = Int(time * rate)
        let count = Int(window * rate)
        guard start >= 0, count > 0, start + count <= samples.count / max(1, channels) else { return nil }
        var sum = 0.0
        for index in start..<(start + count) {
            var value: Double = 0
            for channel in 0..<channels {
                value = max(value, abs(Double(samples[index * channels + channel])))
            }
            sum += value * value
        }
        return sqrt(sum / Double(count))
    }
}

func readAudio(_ url: URL) async -> AudioTrackData? {
    let asset = AVURLAsset(url: url)
    guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
          let reader = try? AVAssetReader(asset: asset) else { return nil }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsBigEndianKey: false
    ]
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    reader.add(output)
    guard reader.startReading() else { return nil }

    var all: [Float] = []
    var rate = 44100.0
    var channels = 1
    while let sample = output.copyNextSampleBuffer() {
        if let fmt = CMSampleBufferGetFormatDescription(sample),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt) {
            rate = asbd.pointee.mSampleRate
            channels = max(1, Int(asbd.pointee.mChannelsPerFrame))
        }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(block, atOffset: 0,
                                    lengthAtOffsetOut: nil,
                                    totalLengthOut: &length,
                                    dataPointerOut: &pointer)
        guard let pointer, length > 0 else { continue }
        let count = length / MemoryLayout<Float>.size
        pointer.withMemoryRebound(to: Float.self, capacity: count) { raw in
            all.append(contentsOf: UnsafeBufferPointer(start: raw, count: count))
        }
    }
    reader.cancelReading()
    guard !all.isEmpty else { return nil }
    return AudioTrackData(samples: all, rate: rate, channels: channels)
}

func exportAudio(_ build: CompositionBuild, to path: String) async -> (Bool, String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    guard let session = AVAssetExportSession(asset: build.composition,
                                             presetName: AVAssetExportPresetAppleM4A) else {
        return (false, "建会话失败")
    }
    session.outputURL = url
    session.outputFileType = .m4a
    session.audioMix = build.audioMix
    await session.export()
    if session.status == .completed { return (true, "") }
    let error = session.error as NSError?
    return (false, "code=\(error?.code ?? 0) \(error?.localizedDescription ?? "")")
}

// MARK: - 测试

var finished = false

Task {
    defer { finished = true }

    // ─────────────────────────────────────────────
    print("\n【1】合并语音区间")
    // ─────────────────────────────────────────────
    let merged = AudioDucker.merge([1.0...2.0, 2.2...3.0, 6.0...7.0], holdGap: 0.3)
    check(merged.count == 2, "近的两段并成一段", "\(merged.count)")
    check(near(merged[0].lowerBound, 1.0) && near(merged[0].upperBound, 3.0),
          "合并后区间正确", "\(merged[0])")

    let unmerged = AudioDucker.merge([1.0...2.0, 2.5...3.0], holdGap: 0.3)
    check(unmerged.count == 2, "间隔够远就不合并", "\(unmerged.count)")

    let overlapping = AudioDucker.merge([1.0...3.0, 2.0...4.0], holdGap: 0.1)
    check(overlapping.count == 1 && near(overlapping[0].upperBound, 4.0),
          "重叠区间合并", "\(overlapping)")

    let unsorted = AudioDucker.merge([6.0...7.0, 1.0...2.0], holdGap: 0.1)
    check(unsorted.count == 2 && near(unsorted[0].lowerBound, 1.0), "乱序输入先排序")

    check(AudioDucker.merge([1.0...1.0, 2.0...2.0], holdGap: 0.5).isEmpty,
          "零长度区间被丢掉")

    // ─────────────────────────────────────────────
    print("\n【2】文件时间 → 时间线时间")
    // ─────────────────────────────────────────────
    let plain = AudioDucker.toTimeline([1.0...2.0], clipStart: 10, sourceStart: 0, speed: 1)
    check(near(plain[0].lowerBound, 11) && near(plain[0].upperBound, 12),
          "片段起点偏移加上去", "\(plain[0])")

    let trimmed = AudioDucker.toTimeline([3.0...4.0], clipStart: 10, sourceStart: 2, speed: 1)
    check(near(trimmed[0].lowerBound, 11) && near(trimmed[0].upperBound, 12),
          "裁掉的入点要减掉", "\(trimmed[0])")

    let fast = AudioDucker.toTimeline([2.0...4.0], clipStart: 0, sourceStart: 0, speed: 2)
    check(near(fast[0].lowerBound, 1) && near(fast[0].upperBound, 2),
          "2 倍速时间减半", "\(fast[0])")

    // ─────────────────────────────────────────────
    print("\n【3】增益曲线")
    // ─────────────────────────────────────────────
    var opts = AudioDucker.Options.medium
    opts.duckRatio = 0.25
    opts.attack = 0.2
    opts.release = 0.4
    let ranges = [2.0...4.0]

    check(near(AudioDucker.speechGain(at: 3.0, ranges: ranges, options: opts), 0.25),
          "区间内压到 duckRatio")
    check(near(AudioDucker.speechGain(at: 1.0, ranges: ranges, options: opts), 1.0),
          "区间外是原音量")
    check(near(AudioDucker.speechGain(at: 1.9, ranges: ranges, options: opts), 0.625),
          "attack 中点是一半", "\(AudioDucker.speechGain(at: 1.9, ranges: ranges, options: opts))")
    check(near(AudioDucker.speechGain(at: 4.2, ranges: ranges, options: opts), 0.625),
          "release 中点是一半", "\(AudioDucker.speechGain(at: 4.2, ranges: ranges, options: opts))")
    check(near(AudioDucker.speechGain(at: 2.0, ranges: ranges, options: opts), 0.25),
          "刚进区间就已经压到位")

    check(near(AudioDucker.fadeGain(at: 0, duration: 10, fadeIn: 1, fadeOut: 1), 0),
          "淡入起点是 0")
    check(near(AudioDucker.fadeGain(at: 0.5, duration: 10, fadeIn: 1, fadeOut: 1), 0.5),
          "淡入中点是 0.5")
    check(near(AudioDucker.fadeGain(at: 5, duration: 10, fadeIn: 1, fadeOut: 1), 1),
          "中间是 1")
    check(near(AudioDucker.fadeGain(at: 10, duration: 10, fadeIn: 1, fadeOut: 1), 0),
          "片尾是 0")
    check(near(AudioDucker.fadeGain(at: 3, duration: 10, fadeIn: 0, fadeOut: 0), 1),
          "没有淡入淡出就是 1")

    // ─────────────────────────────────────────────
    print("\n【4】生成包络")
    // ─────────────────────────────────────────────
    let env = AudioDucker.envelope(speech: [2.0...4.0],
                                   clipStart: 0, clipEnd: 10,
                                   baseLevel: 1.0,
                                   options: opts)
    check(env.count >= 5, "折点数够用", "\(env.count)")
    check(env.first?.time == 0, "从 0 开始", "\(env.first?.time ?? -1)")
    check(near(env.last?.time ?? 0, 10), "到片尾结束", "\(env.last?.time ?? -1)")

    var monotonic = true
    for index in 1..<max(1, env.count) where env[index].time <= env[index - 1].time {
        monotonic = false
    }
    check(monotonic, "时间严格递增")

    var inRange = true
    for point in env where point.time < -0.001 || point.time > 10.001 {
        inRange = false
    }
    check(inRange, "所有折点都在片段范围内")

    // 采样验证形状
    func value(of points: [AudioDucker.Point], at time: Double) -> Double {
        guard points.count >= 2 else { return -1 }
        if time <= points[0].time { return points[0].value }
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            if time <= b.time {
                let span = b.time - a.time
                guard span > 0.0001 else { return b.value }
                let ratio = (time - a.time) / span
                return a.value + (b.value - a.value) * ratio
            }
        }
        return points[points.count - 1].value
    }

    check(near(value(of: env, at: 0.5), 1.0), "语音前是原音量", "\(value(of: env, at: 0.5))")
    check(near(value(of: env, at: 3.0), 0.25, 0.02), "语音中压到 25%", "\(value(of: env, at: 3.0))")
    check(near(value(of: env, at: 6.0), 1.0), "语音后恢复", "\(value(of: env, at: 6.0))")

    // 提前量：语音 2.0 开始，attack 0.2 → 1.8 就开始压
    check(value(of: env, at: 1.79) > 0.98, "提前量之前还没压", "\(value(of: env, at: 1.79))")
    check(value(of: env, at: 1.9) < 0.9, "提前量之内已经开始压", "\(value(of: env, at: 1.9))")

    // 相邻语音：间隔小于 effectiveHoldGap 就不恢复
    let nearSpeech = AudioDucker.envelope(speech: [1.0...2.0, 2.3...3.0],
                                          clipStart: 0, clipEnd: 8,
                                          baseLevel: 1.0,
                                          options: opts)
    check(value(of: nearSpeech, at: 2.15) < 0.6,
          "换气处不抬起来（避免抽气）", "\(value(of: nearSpeech, at: 2.15))")

    let farSpeech = AudioDucker.envelope(speech: [1.0...2.0, 5.0...6.0],
                                         clipStart: 0, clipEnd: 8,
                                         baseLevel: 1.0,
                                         options: opts)
    check(near(value(of: farSpeech, at: 3.5), 1.0),
          "长间隔中间恢复到原音量", "\(value(of: farSpeech, at: 3.5))")

    // 语音从 0 开始 / 到片尾
    let atStart = AudioDucker.envelope(speech: [0.0...2.0], clipStart: 0, clipEnd: 6,
                                       baseLevel: 1.0, options: opts)
    check(near(atStart.first?.value ?? 1, 0.25), "语音从 0 开始，第一点就是压下的",
          "\(atStart.first?.value ?? -1)")

    let atEnd = AudioDucker.envelope(speech: [4.0...6.0], clipStart: 0, clipEnd: 6,
                                     baseLevel: 1.0, options: opts)
    check(near(atEnd.last?.value ?? 1, 0.25), "语音到片尾，最后一点是压下的",
          "\(atEnd.last?.value ?? -1)")

    // 淡入淡出被乘进去
    let faded = AudioDucker.envelope(speech: [3.0...4.0], clipStart: 0, clipEnd: 10,
                                     baseLevel: 1.0, fadeIn: 1.0, fadeOut: 1.0,
                                     options: opts)
    check(near(faded.first?.value ?? 1, 0), "淡入起点是 0", "\(faded.first?.value ?? -1)")
    check(near(faded.last?.value ?? 1, 0), "淡出终点是 0", "\(faded.last?.value ?? -1)")
    check(value(of: faded, at: 0.5) < 0.6, "淡入过程有斜坡", "\(value(of: faded, at: 0.5))")

    // 边界情况
    check(AudioDucker.envelope(speech: [], clipStart: 0, clipEnd: 5,
                               baseLevel: 1, options: opts).isEmpty, "没有语音返回空")
    check(AudioDucker.envelope(speech: [20.0...22.0], clipStart: 0, clipEnd: 5,
                               baseLevel: 1, options: opts).isEmpty, "语音全在片段外返回空")
    check(AudioDucker.envelope(speech: [1.0...2.0], clipStart: 0, clipEnd: 0.02,
                               baseLevel: 1, options: opts).isEmpty, "片段太短返回空")

    // baseLevel 会被乘进去
    let half = AudioDucker.envelope(speech: [2.0...4.0], clipStart: 0, clipEnd: 10,
                                    baseLevel: 0.5, options: opts)
    check(near(half.first?.value ?? 0, 0.5), "原音量 50% 时包络顶是 0.5",
          "\(half.first?.value ?? -1)")
    check(near(value(of: half, at: 3.0), 0.125, 0.02), "压下时是 0.5×25%",
          "\(value(of: half, at: 3.0))")

    // 折点不会被塞得过密
    var minGap = 999.0
    for index in 1..<max(1, env.count) { minGap = min(minGap, env[index].time - env[index - 1].time) }
    check(minGap >= 0.019, "折点间距不小于 20ms", "\(minGap)")

    // ─────────────────────────────────────────────
    print("\n【5】参数与关键帧")
    // ─────────────────────────────────────────────
    let frames = AudioDucker.keyframes(from: env)
    check(frames.count == env.count, "关键帧数与折点数一致")
    check(frames.allSatisfy { $0.easing == .linear }, "全部线性缓动")
    check(frames.first?.time == 0, "第一帧在 0")

    var broken = AudioDucker.Options.medium
    broken.duckRatio = .nan
    broken.attack = -5
    broken.release = 99
    broken.holdGap = .infinity
    let clean = broken.sanitized
    check(near(clean.duckRatio, 0.25), "NaN 回到默认值", "\(clean.duckRatio)")
    check(clean.attack >= 0, "负的提前量被夹到 0", "\(clean.attack)")
    check(clean.release <= 2.0, "过长的恢复被夹住", "\(clean.release)")
    check(clean.holdGap <= 3.0, "无限的停顿阈值被夹住", "\(clean.holdGap)")

    check(near(AudioDucker.decibels(for: 0.25), -12.04, 0.1), "25% ≈ -12 dB",
          "\(AudioDucker.decibels(for: 0.25))")
    check(AudioDucker.decibels(for: 0) < -100, "0 不会算出 NaN")

    // 有效停顿阈值 = max(holdGap, 恢复 + 再压 + 最短平台期)
    let tight = AudioDucker.Options(duckRatio: 0.2, attack: 0.3, release: 0.8,
                                    holdGap: 0.2, minimumPlateau: 0.3)
    check(near(tight.effectiveHoldGap, 1.4), "有效停顿阈值含最短平台期", "\(tight.effectiveHoldGap)")

    // 停顿刚好比「恢复 + 再压」长一点点时，不该抬起来又马上下去
    var edge = AudioDucker.Options.medium
    edge.attack = 0.2
    edge.release = 0.4
    edge.holdGap = 0.1
    edge.minimumPlateau = 0.3
    let edgeEnvelope = AudioDucker.envelope(speech: [1.0...2.0, 2.7...3.5],
                                            clipStart: 0, clipEnd: 6,
                                            baseLevel: 1,
                                            options: edge)
    // 间隔 0.7s，够「恢复(0.4)+再压(0.2)」但不够平台期，应当整段保持压下
    check(value(of: edgeEnvelope, at: 2.35) < 0.6,
          "抬起来不足平台期就不抬", "\(value(of: edgeEnvelope, at: 2.35))")

    // ─────────────────────────────────────────────
    print("\n【6】真导出：读回音频电平")
    // ─────────────────────────────────────────────
    do {
        let musicURL = makeTone(path: "\(dir)/music.wav", seconds: 8,
                                amplitude: 0.5, freq: 440)
        let voiceURL = makeTone(path: "\(dir)/voice.wav", seconds: 8,
                                amplitude: 0.8, freq: 880,
                                bursts: [(1.0, 3.0), (5.0, 7.0)])

        // 先确认静音检测真的能认出这两段语音
        let analysis = SilenceDetector.analyze(url: voiceURL,
                                               thresholdDB: -34,
                                               minSilence: 0.35,
                                               minSpeech: 0.25)
        check(analysis != nil, "能分析配音")
        let speech = analysis?.speech ?? []
        check(speech.count == 2, "识别出 2 段语音", "\(speech.count) \(speech)")

        let speechTimeline = AudioDucker.toTimeline(speech,
                                                    clipStart: 0,
                                                    sourceStart: 0,
                                                    speed: 1)

        var music = TimelineItem(type: .audio, name: "背景音乐", startTime: 0, duration: 8,
                                 assetURL: musicURL)
        music.trackLane = 0
        music.properties.fadeIn = 0
        music.properties.fadeOut = 0

        let points = AudioDucker.envelope(speech: speechTimeline,
                                          clipStart: music.startTime,
                                          clipEnd: music.endTime,
                                          baseLevel: music.properties.volume,
                                          options: .medium)
        check(points.count >= 6, "生成了包络", "\(points.count)")

        music.properties.setKeyframes(AudioDucker.keyframes(from: points), for: .volume)

        // 只把音乐放进合成：配音轨不放，输出里只有音乐，才好量电平
        let build = try await CompositionBuilder.build(items: [music],
                                                       renderSize: ExportResolution.r720p.size,
                                                       fps: 30)
        let (ok, message) = await exportAudio(build, to: "\(dir)/out-duck.m4a")
        check(ok, "带闪避的音乐能导出", message)

        if ok, let audio = await readAudio(URL(fileURLWithPath: "\(dir)/out-duck.m4a")) {
            // 语音在 [1,3] 和 [5,7]，闪避区间大致是 [0.82,3.45] 和 [4.82,7.45]
            let quietBefore = audio.rms(at: 0.3, window: 0.15)
            let ducked1 = audio.rms(at: 2.0, window: 0.3)
            let between = audio.rms(at: 4.0, window: 0.3)
            let ducked2 = audio.rms(at: 6.0, window: 0.3)

            print("  电平：语音前 \(String(format: "%.4f", quietBefore ?? -1))"
                  + " / 语音1 \(String(format: "%.4f", ducked1 ?? -1))"
                  + " / 间隙 \(String(format: "%.4f", between ?? -1))"
                  + " / 语音2 \(String(format: "%.4f", ducked2 ?? -1))")

            if let quietBefore, let ducked1, let between, let ducked2, quietBefore > 0.05 {
                let ratio1 = ducked1 / quietBefore
                let ratio2 = ducked2 / quietBefore
                check(near(ratio1, 0.25, 0.07), "语音 1 期间压到约 25%",
                      String(format: "%.3f", ratio1))
                check(near(ratio2, 0.25, 0.07), "语音 2 期间压到约 25%",
                      String(format: "%.3f", ratio2))
                check(near(between / quietBefore, 1.0, 0.12), "两句之间恢复原音量",
                      String(format: "%.3f", between / quietBefore))
            } else {
                check(false, "读回了可用的电平")
            }
        } else {
            check(false, "能读回导出的音频")
        }
    }

    // ─────────────────────────────────────────────
    print("\n【7】淡入淡出不会被闪避吃掉")
    // ─────────────────────────────────────────────
    do {
        let musicURL = makeTone(path: "\(dir)/music2.wav", seconds: 6,
                                amplitude: 0.5, freq: 440)
        var music = TimelineItem(type: .audio, name: "音乐", startTime: 0, duration: 6,
                                 assetURL: musicURL)
        music.properties.fadeIn = 0.8
        music.properties.fadeOut = 0.8

        let points = AudioDucker.envelope(speech: [2.0...4.0],
                                          clipStart: 0, clipEnd: 6,
                                          baseLevel: 1,
                                          fadeIn: 0.8, fadeOut: 0.8,
                                          options: .medium)
        music.properties.setKeyframes(AudioDucker.keyframes(from: points), for: .volume)

        let build = try await CompositionBuilder.build(items: [music],
                                                       renderSize: ExportResolution.r720p.size,
                                                       fps: 30)
        let (ok, message) = await exportAudio(build, to: "\(dir)/out-fade.m4a")
        check(ok, "带淡入 + 闪避能导出", message)

        if ok, let audio = await readAudio(URL(fileURLWithPath: "\(dir)/out-fade.m4a")) {
            let head = audio.rms(at: 0.02, window: 0.08)
            let mid = audio.rms(at: 4.6, window: 0.2)
            let tail = audio.rms(at: 5.94, window: 0.05)
            print("  电平：片头 \(String(format: "%.4f", head ?? -1))"
                  + " / 中段 \(String(format: "%.4f", mid ?? -1))"
                  + " / 片尾 \(String(format: "%.4f", tail ?? -1))")
            if let head, let mid, let tail, mid > 0.05 {
                check(head < mid * 0.4, "片头有淡入", String(format: "%.3f", head / mid))
                check(tail < mid * 0.4, "片尾有淡出", String(format: "%.3f", tail / mid))
            } else {
                check(false, "读回了可用的电平")
            }
        }
    }

    print("\n─────────────────────────────")
    print("通过 \(passed) / \(passed + failed)")
    if failed > 0 { print("失败 \(failed) 条") }
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
