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
func db(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -.infinity }

let root = "/tmp/aiva-pip/compressorexport"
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

/// 两段电平的 1 kHz 测试音：前一半响、后一半轻。
/// 用两段而不是渐变，是为了能用固定窗口量 RMS，不受释放尾巴影响
func makeTwoLevel(path: String, seconds: Double,
                  loud: Double = 0.4, quiet: Double = 0.05) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    let half = Double(seconds) / 2

    for c in 0..<2 {
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            let amp = t < half ? loud : quiet
            buffer.floatChannelData![c][i] = Float(amp * sin(2 * .pi * 1000 * t))
        }
    }
    try file.write(from: buffer)
    return url
}

let videoURL = try makeVideo(path: "\(root)/plate.mov", seconds: 5)
let toneURL = try makeTwoLevel(path: "\(root)/two-level.caf", seconds: 5)

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: 5, assetURL: videoURL)
videoItem.properties.volume = 0
let audioItem = TimelineItem(type: .audio, name: "测试音", startTime: 0, duration: 5, assetURL: toneURL)
let timeline = [videoItem, audioItem]
print("  素材就绪（1 kHz，前 2.5 s −8 dBFS / 后 2.5 s −26 dBFS）")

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

func windowRMS(_ samples: [Float], from: Double, to: Double) -> Double {
    let start = max(0, Int(from * rate))
    let end = min(samples.count / 2, Int(to * rate))
    guard end > start else { return 0 }
    var sum = 0.0
    for i in start..<end { let v = Double(samples[i * 2]); sum += v * v }
    return sqrt(sum / Double(end - start))
}

func peakOf(_ samples: [Float]) -> Double {
    var p = 0.0
    for v in samples { p = max(p, abs(Double(v))) }
    return p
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
    try await VideoExporter.shared.export(items: timeline, settings: base, to: plainURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: plainURL.path), "基线导出成功")
} catch {
    check(false, "基线导出失败：\(error.localizedDescription)")
}

let plain = await readPCM(plainURL)
check(plain.count > 0, "能读回基线 PCM", "\(plain.count) 个样本")

let loudPlain = db(windowRMS(plain, from: 0.6, to: 2.3))
let quietPlain = db(windowRMS(plain, from: 2.9, to: 4.6))
let rangePlain = loudPlain - quietPlain
print(String(format: "     → 响段 %.1f / 轻段 %.1f dBFS，动态 %.1f dB",
             loudPlain, quietPlain, rangePlain))
check(near(rangePlain, 18, 0.6), "原始动态 18 dB",
      String(format: "%.1f dB", rangePlain))
check(near(db(peakOf(plain)), -8, 0.6), "原始峰值 −8 dBFS",
      String(format: "%.1f dBFS", db(peakOf(plain))))

// ═══════════════════════════════════════════════════
print("\n=== 2. 只开压缩 ===")
// ═══════════════════════════════════════════════════

var compSettings = base
compSettings.compressor.enabled = true
compSettings.compressor.thresholdDB = -20
compSettings.compressor.ratio = 4

let compURL = URL(fileURLWithPath: "\(root)/comp.mp4")
try? FileManager.default.removeItem(at: compURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: compSettings, to: compURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: compURL.path), "带压缩导出成功")
} catch {
    check(false, "带压缩导出失败：\(error.localizedDescription)")
}

let comp = await readPCM(compURL)
let loudComp = db(windowRMS(comp, from: 0.6, to: 2.3))
let quietComp = db(windowRMS(comp, from: 2.9, to: 4.6))
let rangeComp = loudComp - quietComp
print(String(format: "     → 响段 %.1f / 轻段 %.1f dBFS，动态 %.1f dB",
             loudComp, quietComp, rangeComp))

check(near(loudComp, loudPlain, 0.5), "响段回到原电平（补偿量正好抵消）",
      String(format: "%+.2f dB", loudComp - loudPlain))
check(quietComp > quietPlain + 7, "轻段被抬上来",
      String(format: "%+.1f dB", quietComp - quietPlain))
check(rangeComp < rangePlain - 7 && rangeComp > rangePlain - 12,
      "动态范围压掉 7–12 dB",
      String(format: "%.1f → %.1f dB", rangePlain, rangeComp))
check(db(peakOf(comp)) <= -0.9, "峰值没超过 −1 dBFS",
      String(format: "%.2f dBFS", db(peakOf(comp))))

// ═══════════════════════════════════════════════════
print("\n=== 3. 压缩 + −14 LUFS ===")
// ═══════════════════════════════════════════════════

var both = compSettings
both.loudness = .streaming

let bothURL = URL(fileURLWithPath: "\(root)/both.mp4")
try? FileManager.default.removeItem(at: bothURL)
do {
    try await VideoExporter.shared.export(items: timeline, settings: both, to: bothURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: bothURL.path), "压缩 + 响度导出成功")
} catch {
    check(false, "压缩 + 响度导出失败：\(error.localizedDescription)")
}

let bothSamples = await readPCM(bothURL)
let measured = LoudnessMeter.measure(samples: bothSamples, sampleRate: rate, channels: 2)
check(near(measured.integrated, -14, 0.6), "整条落到 −14 LUFS",
      String(format: "%.2f LUFS", measured.integrated))
check(measured.truePeak <= -0.8, "真峰值不超过 −1 dBFS 附近",
      String(format: "%.2f dBTP", measured.truePeak))

let loudBoth = db(windowRMS(bothSamples, from: 0.6, to: 2.3))
let quietBoth = db(windowRMS(bothSamples, from: 2.9, to: 4.6))
print(String(format: "     → 响段 %.1f / 轻段 %.1f dBFS，动态 %.1f dB",
             loudBoth, quietBoth, loudBoth - quietBoth))
check(loudBoth - quietBoth < rangePlain - 5, "响度标准化没有把动态范围还回去",
      String(format: "%.1f dB", loudBoth - quietBoth))

// ═══════════════════════════════════════════════════
print("\n=== 4. 满幅素材 + 极端压缩不削波 ===")
// ═══════════════════════════════════════════════════

let hotToneURL = try makeTwoLevel(path: "\(root)/hot.caf", seconds: 3, loud: 0.99, quiet: 0.2)
var hotItem = TimelineItem(type: .audio, name: "满幅", startTime: 0, duration: 3, assetURL: hotToneURL)
hotItem.properties.volume = 1
let hotVideo = TimelineItem(type: .video, name: "画面", startTime: 0, duration: 3, assetURL: videoURL)
var hotVideoItem = hotVideo
hotVideoItem.properties.volume = 0

var hotSettings = base
hotSettings.compressor.enabled = true
hotSettings.compressor.thresholdDB = -30
hotSettings.compressor.ratio = 8

let hotURL = URL(fileURLWithPath: "\(root)/hot.mp4")
try? FileManager.default.removeItem(at: hotURL)
do {
    try await VideoExporter.shared.export(items: [hotVideoItem, hotItem],
                                          settings: hotSettings, to: hotURL) { _, _ in }
    let hot = await readPCM(hotURL)
    let hotPeak = db(peakOf(hot))
    check(hotPeak <= -0.9, "满幅素材压缩后仍不削波",
          String(format: "%.2f dBFS", hotPeak))
    // 两段各占一半时补偿取中位数（落在两段之间），响的那段净效果是被压低
    check(hotPeak < -2, "峰值确实被压下来了",
          String(format: "%.2f dBFS", hotPeak))
} catch {
    check(false, "满幅导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 报告与日志 ===")
// ═══════════════════════════════════════════════════

do {
    let build = try await CompositionBuilder.build(items: timeline,
                                                   renderSize: CGSize(width: 1280, height: 720),
                                                   fps: 30)
    let result = try await AudioMastering.mastered(build: build,
                                                   target: .off,
                                                   compressor: compSettings.compressor) { _, _ in }
    if let report = result.report?.compressor {
        check(report.triggered, "报告标记为已触发")
        check(near(report.makeupDB, 9.0, 0.8), "补偿量 ≈ 响段的压缩量",
              String(format: "%.2f dB", report.makeupDB))
        check(near(report.maxReductionDB, 9.0, 0.5), "最大压缩量 ≈ 9 dB",
              String(format: "%.2f dB", report.maxReductionDB))
        print("     → \(report.summary)")
    } else {
        check(false, "报告里有压缩这一节")
    }
    check(result.tempURL != nil, "音轨确实被重写过")
    if let temp = result.tempURL { try? FileManager.default.removeItem(at: temp) }
} catch {
    check(false, "直接调 AudioMastering 失败：\(error.localizedDescription)")
}

// 只开压缩时，导出的音轨要真的被替换（不是走了别的分支）
let logDir = ProcessInfo.processInfo.environment["AIVA_LOG_DIR"] ?? ""
if !logDir.isEmpty,
   let files = try? FileManager.default.contentsOfDirectory(atPath: logDir),
   let logName = files.first(where: { $0.hasSuffix(".log") }),
   let text = try? String(contentsOfFile: logDir + "/" + logName, encoding: .utf8) {
    check(text.contains("压缩 · "), "日志里有压缩那一行")
} else {
    print("  ⚠️ 没找到日志文件，跳过日志断言")
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
