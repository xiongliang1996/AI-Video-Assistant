import Foundation
import AVFoundation
import AppKit

var passed = 0
var failed = 0

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    if ok { passed += 1; print("  ✅ \(name)\(detail.isEmpty ? "" : " · \(detail)")") }
    else { failed += 1; print("  ❌ \(name)\(detail.isEmpty ? "" : " · \(detail)")") }
}

func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }
func db(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -200 }

let root = "/tmp/aiva-pip/envelopeexport"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
let renderSize = CGSize(width: 640, height: 360)
let rate = 48000.0
let seconds = 4.0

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

/// 4 秒 1 kHz 正弦，恒定幅度
func makeTone(path: String) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for c in 0..<2 {
        for i in 0..<Int(frames) {
            buffer.floatChannelData![c][i] = Float(0.5 * sin(2 * .pi * 1000 * Double(i) / rate))
        }
    }
    try file.write(from: buffer)
    return url
}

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

func windowRMS(_ samples: [Float], channels: Int, from: Double, to: Double) -> Double {
    let frames = samples.count / max(1, channels)
    let a = max(0, min(frames, Int(from * rate)))
    let b = max(a, min(frames, Int(to * rate)))
    guard b > a else { return 0 }
    var sum = 0.0
    for i in a..<b {
        let v = Double(samples[i * channels])
        sum += v * v
    }
    return sqrt(sum / Double(b - a))
}

let videoURL = try makeVideo(path: "\(root)/plate.mov")
let toneURL = try makeTone(path: "\(root)/tone.caf")

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: seconds, assetURL: videoURL)
videoItem.properties.volume = 0
var audioItem = TimelineItem(type: .audio, name: "测试音", startTime: 0, duration: seconds, assetURL: toneURL)
audioItem.properties.volume = 1.0
audioItem.properties.fadeIn = 0
audioItem.properties.fadeOut = 0
let timeline = [videoItem, audioItem]

var settings = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
settings.loudness = .off
settings.denoise = .off

func export(_ item: TimelineItem, name: String) async -> [Float] {
    let url = URL(fileURLWithPath: "\(root)/\(name).mp4")
    try? FileManager.default.removeItem(at: url)
    do {
        try await VideoExporter.shared.export(items: [videoItem, item], settings: settings, to: url) { _, _ in }
        let (pcm, _) = await readPCM(url)
        return pcm
    } catch {
        print("  ❌ \(name) 导出失败：\(error.localizedDescription)")
        return []
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 1. 基线：无包络 ===")
// ═══════════════════════════════════════════════════

let basePCM = await export(audioItem, name: "base")
check(basePCM.count > 0, "基线导出成功", "\(basePCM.count / 2) 帧")
let baseEarly = windowRMS(basePCM, channels: 2, from: 0.3, to: 1.3)
let baseLate = windowRMS(basePCM, channels: 2, from: 2.5, to: 3.5)
print(String(format: "     前段 %.4f · 后段 %.4f · 差 %.2f dB",
             baseEarly, baseLate, db(baseLate) - db(baseEarly)))
check(near(db(baseLate) - db(baseEarly), 0, 0.5), "无包络时两段电平一致")

// ═══════════════════════════════════════════════════
print("\n=== 2. 包络：2 秒后降到 30% ===")
// ═══════════════════════════════════════════════════

var envelopeItem = audioItem
envelopeItem.properties.setKeyframes([
    Keyframe(time: 0, value: 1.0),
    Keyframe(time: 1.5, value: 1.0),
    Keyframe(time: 2.0, value: 0.3),
    Keyframe(time: 4.0, value: 0.3)
], for: .volume)

let envPCM = await export(envelopeItem, name: "envelope")
check(envPCM.count > 0, "包络导出成功")
let envEarly = windowRMS(envPCM, channels: 2, from: 0.3, to: 1.3)
let envLate = windowRMS(envPCM, channels: 2, from: 2.5, to: 3.5)
print(String(format: "     前段 %.4f · 后段 %.4f", envEarly, envLate))

check(near(db(envEarly) - db(baseEarly), 0, 0.6), "前段仍是原音量",
      String(format: "%.2f dB", db(envEarly) - db(baseEarly)))
let ratio = envLate / max(envEarly, 1e-9)
check(near(ratio, 0.3, 0.02), "后段降到 30%", String(format: "%.3f", ratio))
print(String(format: "     衰减 %.2f dB（期望 −10.46）", db(ratio)))

// 交叉验证：包络后段 vs 基线后段
check(near(db(envLate) - db(baseLate), -10.46, 0.8), "相对基线的衰减量对得上",
      String(format: "%.2f dB", db(envLate) - db(baseLate)))

// ═══════════════════════════════════════════════════
print("\n=== 3. 包络降到 0：该段应当静音 ===")
// ═══════════════════════════════════════════════════

var muteItem = audioItem
muteItem.properties.setKeyframes([
    Keyframe(time: 0, value: 1.0),
    Keyframe(time: 1.8, value: 1.0),
    Keyframe(time: 2.2, value: 0.0),
    Keyframe(time: 4.0, value: 0.0)
], for: .volume)

let mutePCM = await export(muteItem, name: "mute")
check(mutePCM.count > 0, "静音包络导出成功")
let muteEarly = windowRMS(mutePCM, channels: 2, from: 0.3, to: 1.3)
let muteLate = windowRMS(mutePCM, channels: 2, from: 2.6, to: 3.6)
print(String(format: "     前段 %.4f · 后段 %.6f", muteEarly, muteLate))
check(muteEarly > 0.1, "前段还在响")
check(muteLate < 0.002, "后段基本静音", String(format: "%.6f", muteLate))

// ═══════════════════════════════════════════════════
print("\n=== 4. 包络与淡入淡出共存 ===")
// ═══════════════════════════════════════════════════

// 有关键帧时 applyVolume 不再单独发 fadeIn/fadeOut ramp，
// 淡入淡出要靠关键帧自己表达。这里验证「有关键帧 + 设了 fade」不会报错、
// 也不会把音量拉成两套（片段能正常导出，电平仍是包络的值）
var fadeItem = audioItem
fadeItem.properties.fadeIn = 0.5
fadeItem.properties.fadeOut = 0.5
fadeItem.properties.setKeyframes([
    Keyframe(time: 0, value: 1.0),
    Keyframe(time: 4.0, value: 1.0)
], for: .volume)

let fadePCM = await export(fadeItem, name: "fade")
check(fadePCM.count > 0, "包络 + 淡入淡出导出成功")
if fadePCM.count > 0 {
    let head = windowRMS(fadePCM, channels: 2, from: 0.05, to: 0.15)
    let mid = windowRMS(fadePCM, channels: 2, from: 1.5, to: 2.5)
    print(String(format: "     片头 %.4f · 中段 %.4f", head, mid))
    check(near(head / max(mid, 1e-9), 1.0, 0.05), "有关键帧时淡入交给关键帧（片头不额外衰减）",
          String(format: "%.3f", head / max(mid, 1e-9)))
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
