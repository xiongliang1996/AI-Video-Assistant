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

func near(_ a: Double, _ b: Double, _ tol: Double = 0.001) -> Bool { abs(a - b) <= tol }

let root = "/tmp/aiva-pip/loudnessexport"
try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
let renderSize = CGSize(width: 640, height: 360)

// ═══════════════════════════════════════════════════
print("\n=== 准备素材 ===")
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
    let total = Int(seconds * Double(fps))
    for frame in 0..<total {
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

func makeAudioFile(path: String, seconds: Double,
                   amplitude: Double, frequency: Double = 440) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * 48000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for c in 0..<2 {
        for i in 0..<Int(frames) {
            buffer.floatChannelData![c][i] =
                Float(amplitude * sin(2 * .pi * frequency * Double(i) / 48000))
        }
    }
    try file.write(from: buffer)
    return url
}

let videoURL = try makeVideo(path: "\(root)/plate.mov", seconds: 5)
let audioURL = try makeAudioFile(path: "\(root)/voice.caf", seconds: 5, amplitude: 0.0316)
print("  素材就绪")

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: 5, assetURL: videoURL)
videoItem.properties.volume = 0        // 只留口播那一路，别让画面音轨干扰
var audioItem = TimelineItem(type: .audio, name: "口播", startTime: 0, duration: 5, assetURL: audioURL)
let timeline = [videoItem, audioItem]

func measureFile(_ url: URL) async -> LoudnessMeter.Result? {
    let asset = AVURLAsset(url: url)
    guard let build = try? await CompositionBuilder.build(items: [
        TimelineItem(type: .audio, name: "probe", startTime: 0,
                     duration: asset.duration.seconds, assetURL: url)
    ], renderSize: renderSize, fps: 30) else { return nil }
    return try? await AudioMastering.measure(build: build)
}

// ═══════════════════════════════════════════════════
print("\n=== 1. 关掉标准化导出 ===")
// ═══════════════════════════════════════════════════

var plainSettings = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
plainSettings.loudness = .off
let plainURL = URL(fileURLWithPath: "\(root)/plain.mp4")
try? FileManager.default.removeItem(at: plainURL)

do {
    try await VideoExporter.shared.export(items: timeline, settings: plainSettings,
                                          to: plainURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: plainURL.path), "关掉时也能正常导出")
} catch {
    check(false, "关掉时导出失败：\(error.localizedDescription)")
}

let plainLoudness = await measureFile(plainURL)
if let plain = plainLoudness {
    check(near(plain.integrated, -31.4, 1.5), "关掉时响度是素材原样",
          String(format: "%.2f", plain.integrated))
} else {
    check(false, "关掉时能测出响度")
}

// ═══════════════════════════════════════════════════
print("\n=== 2. 开 −14 标准化导出 ===")
// ═══════════════════════════════════════════════════

var masteredSettings = plainSettings
masteredSettings.loudness = .streaming
let masteredURL = URL(fileURLWithPath: "\(root)/mastered.mp4")
try? FileManager.default.removeItem(at: masteredURL)

do {
    try await VideoExporter.shared.export(items: timeline, settings: masteredSettings,
                                          to: masteredURL) { _, _ in }
    check(FileManager.default.fileExists(atPath: masteredURL.path), "开标准化时导出成功")
} catch {
    check(false, "开标准化时导出失败：\(error.localizedDescription)")
}

let masteredLoudness = await measureFile(masteredURL)
if let mastered = masteredLoudness {
    check(near(mastered.integrated, -14, 1.0), "导出文件落在 −14 LUFS",
          String(format: "%.2f", mastered.integrated))
    check(mastered.truePeak <= -0.9, "真峰值没超 −1 dBFS",
          String(format: "%.2f", mastered.truePeak))
    if let plain = plainLoudness {
        let delta = mastered.integrated - plain.integrated
        check(delta > 12 && delta < 20, "比关掉时响了 12–20 dB",
              String(format: "%+.1f dB", delta))
    }
} else {
    check(false, "开标准化后能测出响度")
}

// 视频轨还在（换音频轨不该弄丢画面）
if let asset = try? await AVURLAsset(url: masteredURL).loadTracks(withMediaType: .video) {
    check(asset.count >= 1, "画面轨还在", "\(asset.count) 条")
}

// ═══════════════════════════════════════════════════
print("\n=== 3. 仅导出音频（M4A） ===")
// ═══════════════════════════════════════════════════

let m4aURL = URL(fileURLWithPath: "\(root)/mastered.m4a")
try? FileManager.default.removeItem(at: m4aURL)
do {
    try await AudioExporter.export(items: timeline, to: m4aURL,
                                   loudness: .podcast) { _, _ in }
    check(FileManager.default.fileExists(atPath: m4aURL.path), "M4A 导出成功")
} catch {
    check(false, "M4A 导出失败：\(error.localizedDescription)")
}

if let result = await measureFile(m4aURL) {
    check(near(result.integrated, -16, 1.2), "M4A 落在 −16 LUFS",
          String(format: "%.2f", result.integrated))
} else {
    check(false, "M4A 能测出响度")
}

// ═══════════════════════════════════════════════════
print("\n=== 4. 太响的素材要压下来 ===")
// ═══════════════════════════════════════════════════

let hotURL = try makeAudioFile(path: "\(root)/hot.caf", seconds: 4, amplitude: 0.7)
var hotAudio = TimelineItem(type: .audio, name: "太响", startTime: 0, duration: 4, assetURL: hotURL)
var hotVideo = TimelineItem(type: .video, name: "画面", startTime: 0, duration: 4, assetURL: videoURL)
hotVideo.properties.volume = 0
let hotTimeline = [hotVideo, hotAudio]

var hotSettings = plainSettings
hotSettings.loudness = .broadcast
let hotOut = URL(fileURLWithPath: "\(root)/hot-out.mp4")
try? FileManager.default.removeItem(at: hotOut)
do {
    try await VideoExporter.shared.export(items: hotTimeline, settings: hotSettings,
                                          to: hotOut) { _, _ in }
    if let result = await measureFile(hotOut) {
        check(near(result.integrated, -23, 1.2), "−23 目标能把过响素材压下来",
              String(format: "%.2f", result.integrated))
    } else {
        check(false, "能测出压下来的响度")
    }
} catch {
    check(false, "压响度导出失败：\(error.localizedDescription)")
}

// 清理
for name in ["plain.mp4", "mastered.mp4", "mastered.m4a", "hot-out.mp4"] {
    try? FileManager.default.removeItem(at: URL(fileURLWithPath: "\(root)/\(name)"))
}

print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
