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

let root = "/tmp/aiva-pip/noiseexport"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
let renderSize = CGSize(width: 640, height: 360)

func makeVideo(path: String, seconds: Double) throws -> URL {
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
        adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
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

/// 「几乎没有停顿」的口播：只有前 0.5 秒是纯底噪，之后一直有人声。
/// 这正是自动分位估计会失效的形态——20% 分位落在人声帧上
func makeNonstopVoice(path: String, seconds: Double, noiseAmplitude: Double = 0.03) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames

    var state: UInt64 = 20261128
    func nextNoise() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let u = Double((state >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
        return (u * 2 - 1) * noiseAmplitude
    }

    for c in 0..<2 {
        state = 20261128
        for i in 0..<Int(frames) {
            let t = Double(i) / 48000
            let voiced = t >= 0.5
            var value = nextNoise()
            if voiced {
                value += 0.13 * sin(2 * .pi * 180 * t)
                    + 0.07 * sin(2 * .pi * 360 * t)
                    + 0.035 * sin(2 * .pi * 720 * t)
            }
            buffer.floatChannelData![c][i] = Float(value)
        }
    }
    try file.write(from: buffer)
    return url
}

let videoURL = try makeVideo(path: "\(root)/plate.mov", seconds: 5)
let voiceURL = try makeNonstopVoice(path: "\(root)/nonstop.caf", seconds: 5)

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: 5, assetURL: videoURL)
videoItem.properties.volume = 0
var voiceItem = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: 5, assetURL: voiceURL)
let timeline = [videoItem, voiceItem]
print("  素材就绪（5 秒、只有前 0.5 秒是纯底噪）")

func readPCM(_ url: URL) async -> [Float] {
    let asset = AVURLAsset(url: url)
    guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return [] }
    guard let reader = try? AVAssetReader(asset: asset) else { return [] }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
        AVSampleRateKey: 48000,
        AVNumberOfChannelsKey: 2
    ]
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
    guard reader.canAdd(output) else { return [] }
    reader.add(output)
    guard reader.startReading() else { return [] }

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
    return samples
}

func rmsDB(_ samples: [Float], from: Double, to: Double, channels: Int = 2) -> Double {
    let start = max(0, Int(from * 48000))
    let end = min(samples.count / max(1, channels), Int(to * 48000))
    guard end > start else { return -.infinity }
    var sum = 0.0
    for i in start..<end {
        for c in 0..<channels {
            let v = Double(samples[i * channels + c])
            sum += v * v
        }
    }
    let mean = sum / Double((end - start) * channels)
    guard mean > 0 else { return -.infinity }
    return 10 * log10(mean)
}

// ═══════════════════════════════════════════════════
print("\n=== 1. 基线（不降噪） ===")
// ═══════════════════════════════════════════════════

var baseSettings = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
baseSettings.loudness = .off
baseSettings.denoise = .off

let plainURL = URL(fileURLWithPath: "\(root)/plain.mp4")
try? FileManager.default.removeItem(at: plainURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: baseSettings,
                                          to: plainURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: plainURL.path), "基线导出成功")
} catch {
    check(false, "基线导出失败：\(error.localizedDescription)")
}

let plainSamples = await readPCM(plainURL)
let plainQuiet = rmsDB(plainSamples, from: 0.08, to: 0.45)
let plainVoice = rmsDB(plainSamples, from: 1.0, to: 4.5)
check(plainSamples.count > 0, "能读回基线 PCM", "\(plainSamples.count) 个样本")
check(plainQuiet > -45 && plainQuiet < -28, "基线前 0.5 秒是素材底噪",
      String(format: "%.1f dBFS", plainQuiet))
print(String(format: "     → 人声段基线 %.1f dBFS", plainVoice))

// ═══════════════════════════════════════════════════
print("\n=== 2. 手动框选噪声段导出 ===")
// ═══════════════════════════════════════════════════

var manualSettings = baseSettings
manualSettings.denoise = .medium
manualSettings.noiseSample = NoiseSample(start: 0.05, end: 0.45)

let manualURL = URL(fileURLWithPath: "\(root)/manual.mp4")
try? FileManager.default.removeItem(at: manualURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: manualSettings,
                                          to: manualURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: manualURL.path), "带手动噪声段导出成功")
} catch {
    check(false, "带手动噪声段导出失败：\(error.localizedDescription)")
}

let manualSamples = await readPCM(manualURL)
let manualQuiet = rmsDB(manualSamples, from: 0.08, to: 0.45)
let manualVoice = rmsDB(manualSamples, from: 1.0, to: 4.5)

check(manualSamples.count > 0, "能读回手动降噪后的 PCM", "\(manualSamples.count) 个样本")
check(plainQuiet - manualQuiet > 6, "底噪被压低 6 dB 以上",
      String(format: "%.1f → %.1f dB（−%.1f）", plainQuiet, manualQuiet, plainQuiet - manualQuiet))
check(abs(plainVoice - manualVoice) < 1.5, "人声段基本不动",
      String(format: "%.1f → %.1f dB（%+.2f）", plainVoice, manualVoice, manualVoice - plainVoice))

// 文件时长 / 轨道数没被改写搞坏
do {
    let asset = AVURLAsset(url: manualURL)
    let duration = try await asset.load(.duration).seconds
    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    check(abs(duration - 5.0) < 0.2, "导出时长还是 5 秒", String(format: "%.2f s", duration))
    check(videoTracks.count == 1, "视频轨没丢", "\(videoTracks.count) 条")
    check(audioTracks.count == 1, "音频轨只剩替换后那一条", "\(audioTracks.count) 条")
}

// ═══════════════════════════════════════════════════
print("\n=== 3. 报告与日志 ===")
// ═══════════════════════════════════════════════════

do {
    // 直接调 mastered，拿得到 report 本体
    let build = try await CompositionBuilder.build(items: timeline,
                                                   renderSize: renderSize,
                                                   fps: 30)
    let manual = try await AudioMastering.mastered(build: build,
                                                   target: .off,
                                                   denoise: .medium,
                                                   noiseSample: NoiseSample(start: 0.05, end: 0.45)) { _, _ in }
    check(manual.report?.denoise?.noiseSource == .manual, "报告标记手动噪声段")
    if let report = manual.report?.denoise {
        print("     → \(report.summary)")
        check(report.summary.contains("手动噪声段"), "摘要写明来源")
        check(report.sampledFrames > 50, "采样帧数与 0.4 秒区间匹配",
              "\(report.sampledFrames) 帧")
    }
    if let temp = manual.tempURL { try? FileManager.default.removeItem(at: temp) }

    let auto = try await AudioMastering.mastered(build: build,
                                                 target: .off,
                                                 denoise: .medium,
                                                 noiseSample: nil) { _, _ in }
    check(auto.report?.denoise?.noiseSource == .auto, "不给区间时走自动估计")
    if let report = auto.report?.denoise {
        print("     → \(report.summary)")
    }
    if let temp = auto.tempURL { try? FileManager.default.removeItem(at: temp) }
} catch {
    check(false, "直接调 mastered 失败：\(error.localizedDescription)")
}

// 导出日志里应该留下「手动噪声段」
let logDir = ProcessInfo.processInfo.environment["AIVA_LOG_DIR"] ?? ""
if !logDir.isEmpty {
    let logURL = URL(fileURLWithPath: logDir).appendingPathComponent("app.log")
    let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    check(text.contains("手动噪声段"), "导出日志写明噪声谱来自手动框选")
    check(text.contains("降噪（中等）"), "导出日志记了降噪档位")
} else {
    print("     (未设置 AIVA_LOG_DIR，跳过日志断言)")
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 越界 / 极端区间 ===")
// ═══════════════════════════════════════════════════

var overrun = baseSettings
overrun.denoise = .light
overrun.noiseSample = NoiseSample(start: 4.5, end: 30)   // 远超素材长度

let overrunURL = URL(fileURLWithPath: "\(root)/overrun.mp4")
try? FileManager.default.removeItem(at: overrunURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: overrun,
                                          to: overrunURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: overrunURL.path), "越界区间不会让导出失败")
    let samples = await readPCM(overrunURL)
    check(samples.count > 0, "越界区间也能读回 PCM")
} catch {
    check(false, "越界区间导出失败：\(error.localizedDescription)")
}

var tiny = baseSettings
tiny.denoise = .medium
tiny.noiseSample = NoiseSample(start: 1.0, end: 1.01)   // 短于一个 FFT 窗

let tinyURL = URL(fileURLWithPath: "\(root)/tiny.mp4")
try? FileManager.default.removeItem(at: tinyURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: tiny,
                                          to: tinyURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: tinyURL.path), "过短区间退回自动估计后仍能导出")
} catch {
    check(false, "过短区间导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 只导出音频也吃这个设置 ===")
// ═══════════════════════════════════════════════════

let m4aURL = URL(fileURLWithPath: "\(root)/manual.m4a")
try? FileManager.default.removeItem(at: m4aURL)
do {
    try await AudioExporter.export(items: timeline, to: m4aURL,
                                   loudness: .off, denoise: .medium,
                                   noiseSample: NoiseSample(start: 0.05, end: 0.45)) { _, _ in }
    check(FileManager.default.fileExists(atPath: m4aURL.path), "仅导出音频带手动区间成功")
    let samples = await readPCM(m4aURL)
    let quiet = rmsDB(samples, from: 0.08, to: 0.45)
    check(quiet < manualQuiet + 1.5, "M4A 里底噪同样被压",
          String(format: "%.1f dBFS", quiet))
} catch {
    check(false, "仅导出音频失败：\(error.localizedDescription)")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
