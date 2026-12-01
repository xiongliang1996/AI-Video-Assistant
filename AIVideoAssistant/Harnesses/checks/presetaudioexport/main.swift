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

func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }
func db(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -200 }

let root = "/tmp/aiva-pip/presetaudioexport"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
let renderSize = CGSize(width: 640, height: 360)
let rate = 48000.0
let seconds = 4.0

// ─────────────────────────────────────────────
// 素材
// ─────────────────────────────────────────────

func makeVideo(path: String) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: renderSize.width,
        AVVideoHeightKey: renderSize.height
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: [
                                                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                        kCVPixelBufferWidthKey as String: renderSize.width,
                                                        kCVPixelBufferHeightKey as String: renderSize.height
                                                       ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let fps = 30
    for frame in 0..<Int(seconds * Double(fps)) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let pixelBuffer = buffer else { continue }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let context = CGContext(data: base, width: Int(renderSize.width), height: Int(renderSize.height),
                                bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(red: 0.18, green: 0.42, blue: 0.72, alpha: 1))
        context.fill(CGRect(origin: .zero, size: renderSize))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pixelBuffer,
                       withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    while sem.wait(timeout: .now()) == .timedOut {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    guard writer.status == .completed else {
        throw NSError(domain: "makeVideo", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: writer.error?.localizedDescription ?? "?"])
    }
    return url
}

/// 4 秒素材，模拟「房间里的口播」：
/// - 0–1 s 只有底噪（4 kHz 带限噪声 + 60 Hz 空调隆隆）→ 降噪的自动噪声谱会落在这段
/// - 1–4 s 叠上 220 Hz 语音，每 0.5 s 一个音节包络 → 压缩和响度有东西可做
func makeSpeech(path: String) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames

    // 确定性伪随机：每次跑出来的底噪完全一样，断言才能卡死
    var seed: UInt64 = 0x9E3779B97F4A7C15
    func rnd() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(Int64(bitPattern: seed) >> 11) / Double(1 << 52) * 2 - 1
    }
    // 4 kHz 带限噪声：两个相邻 bin 的正弦，频率抖动由伪随机调制
    let noiseHz = 4000.0
    var noisePhase = 0.0

    for i in 0..<Int(frames) {
        let t = Double(i) / rate
        let noise = 0.02 * sin(2 * .pi * noiseHz * t + noisePhase)
        noisePhase += 0.0
        _ = rnd()
        let rumble = 0.12 * sin(2 * .pi * 60 * t)

        // 音节包络：每 0.5 s 一个 0.32 s 的梯形窗
        var voice = 0.0
        if t >= 1.0 {
            let local = (t - 1.0).truncatingRemainder(dividingBy: 0.5)
            if local < 0.32 {
                let ramp = min(1.0, min(local / 0.02, (0.32 - local) / 0.02))
                voice = 0.25 * max(0, ramp) * sin(2 * .pi * 220 * t)
            }
        }
        let v = Float(voice + noise + rumble)
        for c in 0..<2 { buffer.floatChannelData![c][i] = v }
    }
    try file.write(from: buffer)
    return url
}

// ─────────────────────────────────────────────
// 测量
// ─────────────────────────────────────────────

func readPCM(_ url: URL) async -> (samples: [Float], channels: Int) {
    let asset = AVURLAsset(url: url)
    guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else {
        return ([], 0)
    }
    guard let reader = try? AVAssetReader(asset: asset) else { return ([], 0) }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
        AVSampleRateKey: rate,
        AVNumberOfChannelsKey: 2
    ]
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
    guard reader.canAdd(output) else { return ([], 0) }
    reader.add(output)
    guard reader.startReading() else { return ([], 0) }
    var samples: [Float] = []
    while let buffer = output.copyNextSampleBuffer() {
        defer { CMSampleBufferInvalidate(buffer) }
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { continue }
        var pointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                                 totalLengthOut: nil, dataPointerOut: &pointer)
        guard status == kCMBlockBufferNoErr, let pointer else { continue }
        let count = length / MemoryLayout<Float>.size
        pointer.withMemoryRebound(to: Float.self, capacity: count) { rebound in
            samples.append(contentsOf: UnsafeBufferPointer(start: rebound, count: count))
        }
    }
    return (samples, 2)
}

/// 单频幅度（Goertzel），只取左声道
func tone(_ samples: [Float], channels: Int, hz: Double, from: Double, to: Double) -> Double {
    let frames = samples.count / max(1, channels)
    let start = max(0, min(frames, Int(from * rate)))
    let end = max(start, min(frames, Int(to * rate)))
    let n = end - start
    guard n > 100 else { return 0 }
    let w = 2 * Double.pi * hz / rate
    let coeff = 2 * cos(w)
    var s1 = 0.0, s2 = 0.0
    for i in start..<end {
        let s0 = Double(samples[i * channels]) + coeff * s1 - s2
        s2 = s1
        s1 = s0
    }
    let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
    return sqrt(max(0, power)) * 2 / Double(n)
}

func peakOf(_ samples: [Float]) -> Double {
    var p = 0.0
    for v in samples { p = max(p, abs(Double(v))) }
    return p
}

// ─────────────────────────────────────────────
// 导出
// ─────────────────────────────────────────────

let videoURL = try makeVideo(path: "\(root)/plate.mov")
let speechURL = try makeSpeech(path: "\(root)/room.caf")

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: seconds, assetURL: videoURL)
videoItem.properties.volume = 0
let audioItem = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: seconds, assetURL: speechURL)
let timeline = [videoItem, audioItem]

print("  素材：0–1 s 只有底噪，1–4 s 叠 220 Hz 语音（每 0.5 s 一个音节）")

// ═══════════════════════════════════════════════════
print("\n=== 1. 基线：音频全关 ===")
// ═══════════════════════════════════════════════════

var base = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
base.loudness = .off
base.denoise = .off
base.equalizer = EqualizerSettings()
base.compressor = CompressorSettings()

let baseURL = URL(fileURLWithPath: "\(root)/base.mp4")
try? FileManager.default.removeItem(at: baseURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: base, to: baseURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: baseURL.path), "基线导出成功")
} catch {
    check(false, "基线导出失败：\(error.localizedDescription)")
}

let (basePCM, baseCh) = await readPCM(baseURL)
check(basePCM.count > 0, "能读回基线 PCM", "\(basePCM.count / max(1, baseCh)) 帧")

let baseVoice = tone(basePCM, channels: baseCh, hz: 220, from: 2.0, to: 3.0)
let baseRumble = tone(basePCM, channels: baseCh, hz: 60, from: 2.0, to: 3.0)
let baseNoise = tone(basePCM, channels: baseCh, hz: 4000, from: 0.2, to: 0.9)
let baseLoudness = LoudnessMeter.measure(samples: basePCM, sampleRate: rate, channels: baseCh)
print(String(format: "     语音 %.2f dB · 隆隆 %.2f dB · 底噪 %.2f dB · 响度 %.1f LUFS",
             db(baseVoice), db(baseRumble), db(baseNoise), baseLoudness.integrated))
check(baseVoice > 0.05, "基线里语音在", String(format: "%.3f", baseVoice))
check(baseLoudness.integrated.isFinite, "基线响度可测", baseLoudness.integratedText)

// ═══════════════════════════════════════════════════
print("\n=== 2. 从「口播 1080p」预设拼出导出设置 ===")
// ═══════════════════════════════════════════════════

guard let talkingHead = ExportPresetLibrary.builtins.first(where: { $0.name == "口播 1080p" }),
      let recipe = talkingHead.audio else {
    print("  ❌ 内置里没有带音频的「口播 1080p」")
    exit(1)
}

// 这就是 AppState.applyExportPreset 干的事：画面走 preset.settings，音频走 recipe
var presetSettings = talkingHead.settings
presetSettings.loudness = recipe.loudness
presetSettings.denoise = recipe.denoise
presetSettings.equalizer = recipe.equalizer
presetSettings.compressor = recipe.compressor
presetSettings.resolution = .r720p   // 缩短导出时间，音频链路与分辨率无关

check(presetSettings.loudness == .streaming, "拼出来的响度目标 −14")
check(presetSettings.equalizer.enabled, "拼出来的均衡已启用")
check(presetSettings.compressor.enabled, "拼出来的压缩已启用")

let presetURL = URL(fileURLWithPath: "\(root)/preset.mp4")
try? FileManager.default.removeItem(at: presetURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: presetSettings, to: presetURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: presetURL.path), "口播预设导出成功")
} catch {
    check(false, "口播预设导出失败：\(error.localizedDescription)")
}

let (presetPCM, presetCh) = await readPCM(presetURL)
check(presetPCM.count > 0, "能读回预设导出 PCM")

let presetVoice = tone(presetPCM, channels: presetCh, hz: 220, from: 2.0, to: 3.0)
let presetRumble = tone(presetPCM, channels: presetCh, hz: 60, from: 2.0, to: 3.0)
let presetNoise = tone(presetPCM, channels: presetCh, hz: 4000, from: 0.2, to: 0.9)
let presetLoudness = LoudnessMeter.measure(samples: presetPCM, sampleRate: rate, channels: presetCh)
print(String(format: "     语音 %.2f dB · 隆隆 %.2f dB · 底噪 %.2f dB · 响度 %.1f LUFS",
             db(presetVoice), db(presetRumble), db(presetNoise), presetLoudness.integrated))

// 响度：整条链路的目标就是 −14
check(near(presetLoudness.integrated, -14, 1.5), "响度落到 −14 LUFS",
      String(format: "%.2f LUFS", presetLoudness.integrated))

// 低切 80 Hz：60 Hz 的隆隆要被压下去。二阶 Butterworth 在 0.75 倍截止频率处约 −6 dB，
// 叠上整体增益后看「隆隆相对语音的比例」才可靠
let baseRatio = db(baseRumble) - db(baseVoice)
let presetRatio = db(presetRumble) - db(presetVoice)
print(String(format: "     隆隆/语音 比例：基线 %.1f dB → 预设 %.1f dB", baseRatio, presetRatio))
check(presetRatio < baseRatio - 5, "低切把 60 Hz 压下去了",
      String(format: "%.1f dB", presetRatio - baseRatio))

// 降噪：4 kHz 底噪相对语音的比例要下降
let baseNoiseRatio = db(baseNoise) - db(baseVoice)
let presetNoiseRatio = db(presetNoise) - db(presetVoice)
print(String(format: "     底噪/语音 比例：基线 %.1f dB → 预设 %.1f dB", baseNoiseRatio, presetNoiseRatio))
check(presetNoiseRatio < baseNoiseRatio - 4, "降噪把 4 kHz 底噪压下去了",
      String(format: "%.1f dB", presetNoiseRatio - baseNoiseRatio))

// 语音本身不能没：中频不该被降噪和低切一起吃掉
check(db(presetVoice) > db(baseVoice) - 6, "语音还在（没被削光）",
      String(format: "%.1f → %.1f dB", db(baseVoice), db(presetVoice)))

// 峰值不越界
let presetPeak = db(peakOf(presetPCM))
check(presetPeak < -0.5, "峰值没顶到 0 dBFS", String(format: "%.2f dBFS", presetPeak))

// ═══════════════════════════════════════════════════
print("\n=== 3. 只换音频配方，画面参数不该受影响 ===")
// ═══════════════════════════════════════════════════

var quietRecipe = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
quietRecipe.loudness = .off
quietRecipe.denoise = .off
let quietURL = URL(fileURLWithPath: "\(root)/quiet.mp4")
try? FileManager.default.removeItem(at: quietURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: quietRecipe, to: quietURL) { _, _ in }
    let (quietPCM, quietCh) = await readPCM(quietURL)
    let quietLoudness = LoudnessMeter.measure(samples: quietPCM, sampleRate: rate, channels: quietCh)
    check(quietLoudness.integrated != presetLoudness.integrated,
          "关掉配方后响度确实不同",
          String(format: "%.1f vs %.1f", quietLoudness.integrated, presetLoudness.integrated))
    let qRumble = tone(quietPCM, channels: quietCh, hz: 60, from: 2.0, to: 3.0)
    let qVoice = tone(quietPCM, channels: quietCh, hz: 220, from: 2.0, to: 3.0)
    check(db(qRumble) - db(qVoice) > presetRatio + 4, "关掉配方后 60 Hz 回来了",
          String(format: "%.1f dB", db(qRumble) - db(qVoice)))
} catch {
    check(false, "关配方导出失败：\(error.localizedDescription)")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
