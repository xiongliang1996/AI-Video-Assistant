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

let root = "/tmp/aiva-pip/eqexport"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
let renderSize = CGSize(width: 640, height: 360)
let rate = 48000.0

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

/// 多分量测试音：50 Hz 隆隆 + 1 kHz / 2.5 kHz / 12 kHz 三个探针
func makeTone(path: String, seconds: Double) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames

    for c in 0..<2 {
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            let value = 0.10 * sin(2 * .pi * 50 * t)
                + 0.10 * sin(2 * .pi * 1000 * t)
                + 0.10 * sin(2 * .pi * 2500 * t)
                + 0.05 * sin(2 * .pi * 12000 * t)
            buffer.floatChannelData![c][i] = Float(value)
        }
    }
    try file.write(from: buffer)
    return url
}

let videoURL = try makeVideo(path: "\(root)/plate.mov", seconds: 5)
let toneURL = try makeTone(path: "\(root)/tone.caf", seconds: 5)

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: 5, assetURL: videoURL)
videoItem.properties.volume = 0
let audioItem = TimelineItem(type: .audio, name: "测试音", startTime: 0, duration: 5, assetURL: toneURL)
let timeline = [videoItem, audioItem]
print("  素材就绪（50 Hz + 1 k + 2.5 k + 12 k）")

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
        AVSampleRateKey: rate,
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

/// Goertzel 单频点功率（dB），只取左声道
func toneDB(_ samples: [Float], hz: Double, from: Double, to: Double) -> Double {
    let start = max(0, Int(from * rate))
    let end = min(samples.count / 2, Int(to * rate))
    guard end > start else { return -.infinity }
    let n = end - start
    let coeff = 2 * cos(2 * Double.pi * hz / rate)
    var s1 = 0.0, s2 = 0.0
    for i in start..<end {
        let v = Double(samples[i * 2])
        let s0 = v + coeff * s1 - s2
        s2 = s1
        s1 = s0
    }
    let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
    return 10 * log10(max(power, 1e-30) / Double(n * n))
}

// ═══════════════════════════════════════════════════
print("\n=== 1. 基线 ===")
// ═══════════════════════════════════════════════════

var base = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
base.loudness = .off
base.denoise = .off

let plainURL = URL(fileURLWithPath: "\(root)/plain.mp4")
try? FileManager.default.removeItem(at: plainURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: base,
                                          to: plainURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: plainURL.path), "基线导出成功")
} catch {
    check(false, "基线导出失败：\(error.localizedDescription)")
}

let plain = await readPCM(plainURL)
check(plain.count > 0, "能读回基线 PCM", "\(plain.count) 个样本")

let probes = [50.0, 1000.0, 2500.0, 12000.0]
var plainLevels: [Double] = []
for hz in probes {
    plainLevels.append(toneDB(plain, hz: hz, from: 1.0, to: 4.0))
}
print("     → 基线：" + zip(probes, plainLevels)
    .map { String(format: "%.0f Hz %.1f dB", $0, $1) }
    .joined(separator: " · "))

// ═══════════════════════════════════════════════════
print("\n=== 2. 开均衡导出 ===")
// ═══════════════════════════════════════════════════

var eqSettings = base
eqSettings.equalizer.enabled = true
eqSettings.equalizer.lowCutHz = 80
eqSettings.equalizer.midGainDB = 4
eqSettings.equalizer.highGainDB = 3

let eqURL = URL(fileURLWithPath: "\(root)/eq.mp4")
try? FileManager.default.removeItem(at: eqURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: eqSettings,
                                          to: eqURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: eqURL.path), "带均衡导出成功")
} catch {
    check(false, "带均衡导出失败：\(error.localizedDescription)")
}

let eqSamples = await readPCM(eqURL)
var eqLevels: [Double] = []
for hz in probes {
    eqLevels.append(toneDB(eqSamples, hz: hz, from: 1.0, to: 4.0))
}
print("     → 均衡后：" + zip(probes, eqLevels)
    .map { String(format: "%.0f Hz %.1f dB", $0, $1) }
    .joined(separator: " · "))

let delta = zip(plainLevels, eqLevels).map { $1 - $0 }
check(delta[0] < -6, "50 Hz 被低切压掉 6 dB 以上", String(format: "%+.1f dB", delta[0]))
check(abs(delta[1]) < 1.0, "1 kHz 只被裙边带到一点", String(format: "%+.2f dB", delta[1]))
check(abs(delta[2] - 4) < 1.0, "2.5 kHz 提升约 4 dB", String(format: "%+.2f dB", delta[2]))
check(abs(delta[3] - 2.7) < 1.2, "12 kHz 被高架带到约 +2.7 dB",
      String(format: "%+.2f dB", delta[3]))

// ═══════════════════════════════════════════════════
print("\n=== 3. 报告与日志 ===")
// ═══════════════════════════════════════════════════

do {
    let build = try await CompositionBuilder.build(items: timeline,
                                                   renderSize: renderSize,
                                                   fps: 30)
    let result = try await AudioMastering.mastered(build: build,
                                                   target: .off,
                                                   denoise: .off,
                                                   equalizer: eqSettings.equalizer) { _, _ in }
    check(result.report?.equalizer != nil, "报告里有均衡结果")
    if let report = result.report?.equalizer {
        print("     → \(report.summary)")
        check(report.bands.count == 3, "三段都记了", "\(report.bands.count) 段")
        check(report.summary.contains("低切 80 Hz"), "低切频率正确")
        check(report.summary.contains("+4.0") && report.summary.contains("+3.0"),
              "两个增益都对")
    }
    check(result.tempURL != nil, "生成了替换用的临时音轨")
    if let temp = result.tempURL { try? FileManager.default.removeItem(at: temp) }
} catch {
    check(false, "直接调 mastered 失败：\(error.localizedDescription)")
}

let logDir = ProcessInfo.processInfo.environment["AIVA_LOG_DIR"] ?? ""
if !logDir.isEmpty {
    let logURL = URL(fileURLWithPath: logDir).appendingPathComponent("app.log")
    let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    check(text.contains("均衡 · "), "导出日志记了均衡")
    check(text.contains("低切 80 Hz"), "日志里有低切参数")
} else {
    print("     (未设置 AIVA_LOG_DIR，跳过日志断言)")
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 与降噪 / 响度组合 ===")
// ═══════════════════════════════════════════════════

var combo = eqSettings
combo.denoise = .light
combo.loudness = .streaming

let comboURL = URL(fileURLWithPath: "\(root)/combo.mp4")
try? FileManager.default.removeItem(at: comboURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: combo,
                                          to: comboURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: comboURL.path), "三段前处理 + 响度一起跑成功")
    let samples = await readPCM(comboURL)
    let low = toneDB(samples, hz: 50, from: 1.0, to: 4.0)
    check(low < plainLevels[0] - 4, "组合链路里低切仍然生效",
          String(format: "%.1f → %.1f dB", plainLevels[0], low))

    // 响度目标应该被拉到 −14 附近
    let measured = LoudnessMeter.measure(samples: samples, sampleRate: rate, channels: 2)
    check(abs(measured.integrated + 14) < 1.5, "整体响度落到 −14 LUFS",
          String(format: "%.1f LUFS", measured.integrated))
} catch {
    check(false, "组合导出失败：\(error.localizedDescription)")
}

do {
    let build = try await CompositionBuilder.build(items: timeline,
                                                   renderSize: renderSize,
                                                   fps: 30)
    let result = try await AudioMastering.mastered(build: build,
                                                   target: .streaming,
                                                   denoise: .light,
                                                   equalizer: eqSettings.equalizer) { _, _ in }
    check(result.report?.equalizer != nil, "组合报告里有均衡")
    check(result.report?.denoise != nil, "组合报告里有降噪")
    if let summary = result.report?.summary {
        print("     → \(summary)")
    }
    if let temp = result.tempURL { try? FileManager.default.removeItem(at: temp) }
} catch {
    check(false, "组合 mastered 失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 只导出音频 ===")
// ═══════════════════════════════════════════════════

let m4aURL = URL(fileURLWithPath: "\(root)/eq.m4a")
try? FileManager.default.removeItem(at: m4aURL)
do {
    try await AudioExporter.export(items: timeline, to: m4aURL,
                                   loudness: .off, denoise: .off,
                                   equalizer: eqSettings.equalizer) { _, _ in }
    check(FileManager.default.fileExists(atPath: m4aURL.path), "仅音频导出带均衡成功")
    let samples = await readPCM(m4aURL)
    let low = toneDB(samples, hz: 50, from: 1.0, to: 4.0)
    let mid = toneDB(samples, hz: 2500, from: 1.0, to: 4.0)
    check(low < plainLevels[0] - 6, "M4A 里 50 Hz 同样被压",
          String(format: "%.1f dB", low))
    check(mid > plainLevels[2] + 2.5, "M4A 里 2.5 kHz 同样被提",
          String(format: "%.1f dB", mid))
} catch {
    check(false, "仅音频导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════════
print("\n=== 6. 关闭时不写音轨 ===")
// ═══════════════════════════════════════════════════

do {
    let build = try await CompositionBuilder.build(items: timeline,
                                                   renderSize: renderSize,
                                                   fps: 30)
    var off = EqualizerSettings()
    off.enabled = false
    let result = try await AudioMastering.mastered(build: build,
                                                   target: .off,
                                                   denoise: .off,
                                                   equalizer: off) { _, _ in }
    check(result.report == nil, "全关时不产出报告")
    check(result.tempURL == nil, "全关时不写临时音轨")
} catch {
    check(false, "全关路径失败：\(error.localizedDescription)")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
