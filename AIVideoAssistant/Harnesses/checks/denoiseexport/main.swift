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

let root = "/tmp/aiva-pip/denoiseexport"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
let renderSize = CGSize(width: 640, height: 360)

// ═══════════════════════════════════════════════════
print("=== 准备素材 ===")
// ═══════════════════════════════════════════════════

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

/// 带底噪的模拟口播：0–0.8 与 2.6–3.2 是停顿，其余是人声
func makeNoisyVoice(path: String, seconds: Double, noiseAmplitude: Double = 0.03) throws -> URL {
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
            let voiced = (t >= 0.8 && t < 2.6) || (t >= 3.2 && t < 4.8)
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
let voiceURL = try makeNoisyVoice(path: "\(root)/noisy.caf", seconds: 5)

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: 5, assetURL: videoURL)
videoItem.properties.volume = 0
var voiceItem = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: 5, assetURL: voiceURL)
let timeline = [videoItem, voiceItem]
print("  素材就绪（5 秒带底噪口播）")

/// 读回任意音视频文件的 PCM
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
print("\n=== 1. 不开降噪导出（基线） ===")
// ═══════════════════════════════════════════════════

var baseSettings = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
baseSettings.loudness = .off
baseSettings.denoise = .off

let plainURL = URL(fileURLWithPath: "\(root)/plain.mp4")
try? FileManager.default.removeItem(at: plainURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: baseSettings,
                                          to: plainURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: plainURL.path), "关掉降噪也能正常导出")
} catch {
    check(false, "关掉降噪时导出失败：\(error.localizedDescription)")
}

let plainSamples = await readPCM(plainURL)
let plainQuiet = rmsDB(plainSamples, from: 0.15, to: 0.7)
let plainVoice = rmsDB(plainSamples, from: 1.2, to: 2.2)
check(plainSamples.count > 0, "能读回基线文件的 PCM", "\(plainSamples.count) 个样本")
check(plainQuiet > -45 && plainQuiet < -28, "基线停顿段是素材底噪",
      String(format: "%.1f dBFS", plainQuiet))

// ═══════════════════════════════════════════════════
print("\n=== 2. 中等降噪导出 ===")
// ═══════════════════════════════════════════════════

var mediumSettings = baseSettings
mediumSettings.denoise = .medium

let mediumURL = URL(fileURLWithPath: "\(root)/medium.mp4")
try? FileManager.default.removeItem(at: mediumURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: mediumSettings,
                                          to: mediumURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: mediumURL.path), "中等降噪导出成功")
} catch {
    check(false, "中等降噪导出失败：\(error.localizedDescription)")
}

let mediumSamples = await readPCM(mediumURL)
let mediumQuiet = rmsDB(mediumSamples, from: 0.15, to: 0.7)
let mediumVoice = rmsDB(mediumSamples, from: 1.2, to: 2.2)
check(mediumQuiet < plainQuiet - 8, "停顿段噪声明显下降",
      String(format: "%.1f → %.1f dBFS（%.1f dB）",
             plainQuiet, mediumQuiet, plainQuiet - mediumQuiet))
check(abs(mediumVoice - plainVoice) < 1.5, "人声电平基本不变",
      String(format: "%.1f → %.1f dBFS", plainVoice, mediumVoice))
check(mediumVoice > mediumQuiet + 20, "降噪后语音与底噪拉开 20 dB 以上",
      String(format: "%.1f vs %.1f", mediumVoice, mediumQuiet))

// 画面没被弄丢
if let tracks = try? await AVURLAsset(url: mediumURL).loadTracks(withMediaType: .video) {
    check(tracks.count >= 1, "画面轨还在", "\(tracks.count) 条")
}
let mediumSize = (try? FileManager.default.attributesOfItem(atPath: mediumURL.path)[.size] as? Int) ?? 0
check(mediumSize > 100_000, "文件不是空壳", "\(mediumSize / 1024) KB")

// ═══════════════════════════════════════════════════
print("\n=== 3. 强力降噪比中等更狠 ===")
// ═══════════════════════════════════════════════════

var strongSettings = baseSettings
strongSettings.denoise = .strong
let strongURL = URL(fileURLWithPath: "\(root)/strong.mp4")
try? FileManager.default.removeItem(at: strongURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: strongSettings,
                                          to: strongURL) { _, _ in }
    let strongSamples = await readPCM(strongURL)
    let strongQuiet = rmsDB(strongSamples, from: 0.15, to: 0.7)
    check(strongQuiet < mediumQuiet - 3, "强力比中等再低 3 dB 以上",
          String(format: "%.1f → %.1f dBFS", mediumQuiet, strongQuiet))
} catch {
    check(false, "强力降噪导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 只导出音频（M4A）+ 降噪 ===")
// ═══════════════════════════════════════════════════

let m4aURL = URL(fileURLWithPath: "\(root)/denoised.m4a")
try? FileManager.default.removeItem(at: m4aURL)
do {
    try await AudioExporter.export(items: timeline, to: m4aURL,
                                   loudness: .off, denoise: .medium) { _, _ in }
    check(FileManager.default.fileExists(atPath: m4aURL.path), "M4A 降噪导出成功")
    let m4aSamples = await readPCM(m4aURL)
    let m4aQuiet = rmsDB(m4aSamples, from: 0.15, to: 0.7)
    check(m4aQuiet < plainQuiet - 6, "M4A 里的底噪也降下来了",
          String(format: "%.1f dBFS（基线 %.1f）", m4aQuiet, plainQuiet))
} catch {
    check(false, "M4A 降噪导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 降噪 + 响度同时开（顺序验证） ===")
// ═══════════════════════════════════════════════════

var bothSettings = baseSettings
bothSettings.denoise = .medium
bothSettings.loudness = .streaming
let bothURL = URL(fileURLWithPath: "\(root)/both.mp4")
try? FileManager.default.removeItem(at: bothURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: bothSettings,
                                          to: bothURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: bothURL.path), "降噪 + 响度同时开能导出")
    let bothSamples = await readPCM(bothURL)
    let bothQuiet = rmsDB(bothSamples, from: 0.15, to: 0.7)
    let bothVoice = rmsDB(bothSamples, from: 1.2, to: 2.2)
    check(bothQuiet < plainQuiet - 6, "底噪仍然降下来了",
          String(format: "%.1f dBFS", bothQuiet))
    check(bothVoice > plainVoice + 2, "人声被提到目标响度",
          String(format: "%.1f → %.1f dBFS", plainVoice, bothVoice))

    // 人声的位移必须等于增益决策：如果降噪在增益之后又削了一次，
    // 这条就会对不上
    if let probeBuild = try? await CompositionBuilder.build(items: timeline,
                                                           renderSize: renderSize, fps: 30),
       let debugResult = try? await AudioMastering.mastered(build: probeBuild, target: .streaming,
                                                            denoise: .medium) { _, _ in },
       let rep = debugResult.report {
        print(String(format: "     测得 %.2f LUFS / 峰值 %.2f dBFS / 增益 %+.2f dB / 受峰值限制 %@ / 削波 %d",
                     rep.measured.integrated, rep.measured.truePeak, rep.gain,
                     rep.limitedByPeak ? "是" : "否", rep.clippedSamples))
        check(!rep.limitedByPeak, "这条素材不该被峰值卡住")
        let shift = bothVoice - plainVoice
        check(abs(shift - rep.gain) < 1.2, "人声位移与增益一致（没被降噪额外削）",
              String(format: "%+.2f vs %+.2f dB", shift, rep.gain))
        if let temp = debugResult.tempURL { try? FileManager.default.removeItem(at: temp) }
    } else {
        check(false, "能拿到增益决策")
    }

    // 用官方口径再量一次
    let probe = TimelineItem(type: .audio, name: "probe", startTime: 0, duration: 5, assetURL: bothURL)
    if let build = try? await CompositionBuilder.build(items: [probe],
                                                       renderSize: renderSize, fps: 30),
       let result = try? await AudioMastering.measure(build: build) {
        check(abs(result.integrated - (-14)) < 1.5, "整体响度落在 −14 LUFS 附近",
              String(format: "%.2f LUFS", result.integrated))
    } else {
        check(false, "能测出整体响度")
    }
} catch {
    check(false, "降噪 + 响度导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════════
print("\n=== 6. 直接验证管线：降噪先于测响度 ===")
// ═══════════════════════════════════════════════════

do {
    guard let build = try? await CompositionBuilder.build(items: timeline,
                                                          renderSize: renderSize, fps: 30) else {
        check(false, "能构建合成")
        exit(1)
    }
    // 只开降噪，不开响度
    let result = try await AudioMastering.mastered(build: build, target: .off,
                                                   denoise: .medium) { _, _ in }
    check(result.tempURL != nil, "只开降噪也会重写音轨")
    if let report = result.report {
        check(report.denoise != nil, "报告里带降噪结果")
        check(report.gain == 0, "没开响度时增益为 0", String(format: "%.2f", report.gain))
        if let denoise = report.denoise {
            check(denoise.reductionDB > 0, "报告有衰减量",
                  String(format: "%.2f dB", denoise.reductionDB))
            check(!denoise.summary.isEmpty, "摘要非空", denoise.summary)
        }
        check(report.summary.hasPrefix("降噪"), "只降噪时摘要以「降噪」开头", report.summary)
    } else {
        check(false, "应该有报告")
    }
    // 读替换后的音轨，确认底噪真的降了
    if let pcm = try? await AudioMastering.renderPCM(composition: result.build.composition,
                                                     audioMix: result.build.audioMix) {
        let before = rmsDB(await readPCM(plainURL), from: 0.15, to: 0.7)
        let after = rmsDB(pcm.samples, from: 0.15, to: 0.7)
        check(after < before - 8, "合成里的音轨确实是降噪后的",
              String(format: "%.1f → %.1f dBFS", before, after))
        check(pcm.channels == 2, "替换后的音轨还是立体声", "\(pcm.channels) ch")
    } else {
        check(false, "能读回替换后的音轨")
    }
    if let temp = result.tempURL { try? FileManager.default.removeItem(at: temp) }
}

// 清理
for name in ["plain.mp4", "medium.mp4", "strong.mp4", "denoised.m4a", "both.mp4"] {
    try? FileManager.default.removeItem(at: URL(fileURLWithPath: "\(root)/\(name)"))
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
