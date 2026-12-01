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

let root = "/tmp/aiva-pip/cliploudnessexport"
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
    for frame in 0..<Int(seconds * 30) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let pixelBuffer = buffer else { continue }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer)!,
                                width: Int(renderSize.width), height: Int(renderSize.height),
                                bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(red: 0.18, green: 0.42, blue: 0.72, alpha: 1))
        context.fill(CGRect(origin: .zero, size: renderSize))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(pixelBuffer,
                       withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    while sem.wait(timeout: .now()) == .timedOut {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return url
}

/// 恒定幅度的 2 秒音
func makeTone(path: String, amplitude: Double) throws -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
    let frames = AVAudioFrameCount(2 * rate)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
    buf.frameLength = frames
    for c in 0..<2 {
        for i in 0..<Int(frames) {
            buf.floatChannelData![c][i] = Float(amplitude * sin(2 * .pi * 1000 * Double(i) / rate))
        }
    }
    try file.write(from: buf)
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
    reader.add(out)
    guard reader.startReading() else { return [] }
    var all: [Float] = []
    while let sb = out.copyNextSampleBuffer() {
        defer { CMSampleBufferInvalidate(sb) }
        guard let blk = CMSampleBufferGetDataBuffer(sb) else { continue }
        let len = CMBlockBufferGetDataLength(blk)
        guard len > 0 else { continue }
        var p: UnsafeMutablePointer<Int8>?
        let st = CMBlockBufferGetDataPointer(blk, atOffset: 0, lengthAtOffsetOut: nil,
                                             totalLengthOut: nil, dataPointerOut: &p)
        guard st == kCMBlockBufferNoErr, let p else { continue }
        let n = len / MemoryLayout<Float>.size
        p.withMemoryRebound(to: Float.self, capacity: n) {
            all.append(contentsOf: UnsafeBufferPointer(start: $0, count: n))
        }
    }
    return all
}

func windowRMS(_ samples: [Float], from: Double, to: Double) -> Double {
    let frames = samples.count / 2
    let a = max(0, min(frames, Int(from * rate)))
    let b = max(a, min(frames, Int(to * rate)))
    guard b > a else { return 0 }
    var sum = 0.0
    for i in a..<b { let v = Double(samples[i * 2]); sum += v * v }
    return sqrt(sum / Double(b - a))
}

let videoURL = try makeVideo(path: "\(root)/plate.mov")
let loudURL = try makeTone(path: "\(root)/loud.caf", amplitude: 0.5)
let quietURL = try makeTone(path: "\(root)/quiet.caf", amplitude: 0.25)

var videoItem = TimelineItem(type: .video, name: "画面", startTime: 0, duration: seconds,
                             assetURL: videoURL)
videoItem.properties.volume = 0

var loudItem = TimelineItem(type: .audio, name: "录音 A", startTime: 0, duration: 2,
                            assetURL: loudURL)
loudItem.properties.volume = 1.0
loudItem.properties.fadeIn = 0
loudItem.properties.fadeOut = 0
loudItem.trackLane = 1

var quietItem = TimelineItem(type: .audio, name: "录音 B", startTime: 2, duration: 2,
                             assetURL: quietURL)
quietItem.properties.volume = 1.0
quietItem.properties.fadeIn = 0
quietItem.properties.fadeOut = 0
quietItem.trackLane = 1

var settings = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
settings.loudness = .off
settings.denoise = .off

// ═══════════════════════════════════════════════
print("\n=== 1. 基线：不对齐 ===")
// ═══════════════════════════════════════════════

let baseURL = URL(fileURLWithPath: "\(root)/base.mp4")
try? FileManager.default.removeItem(at: baseURL)
do {
    try await VideoExporter.shared.export(items: [videoItem, loudItem, quietItem],
                                          settings: settings, to: baseURL) { _, _ in }
    let pcm = await readPCM(baseURL)
    let a = windowRMS(pcm, from: 0.4, to: 1.6)
    let b = windowRMS(pcm, from: 2.4, to: 3.6)
    print(String(format: "     A %.4f · B %.4f · 差 %.2f dB", a, b, db(b) - db(a)))
    check(near(db(b) - db(a), -6.02, 0.6), "基线两段差 6 dB",
          String(format: "%.2f dB", db(b) - db(a)))
} catch {
    check(false, "基线导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════
print("\n=== 2. 通过 AppState 对齐到最响 ===")
// ═══════════════════════════════════════════════

let liveURL = URL(fileURLWithPath: "\(root)/live-presets.json")
try? FileManager.default.removeItem(at: liveURL)
ExportPresetStore.overrideURL = liveURL

let app = await MainActor.run { () -> AppState in
    let app = AppState.shared
    var project = app.currentProject
    project.settings = settings
    app.currentProject = project
    app.timeline = [videoItem, loudItem, quietItem]
    app.selectedItemIDs = [loudItem.id, quietItem.id]
    return app
}

await MainActor.run { app.beginClipLoudnessAlign() }

var spins = 0
while spins < 300 {
    let done = await MainActor.run { !app.measuringClipLoudness }
    if done { break }
    try? await Task.sleep(nanoseconds: 80_000_000)
    spins += 1
}
check(spins < 300, "测量完成", "\(spins) 轮")

let plan = await MainActor.run { app.clipLoudnessPlan }
check(plan.count == 2, "两个方案", "\(plan.count)")

for row in plan {
    print(String(format: "     %@ %.1f LUFS → %@ · 音量 %.0f%%",
                 row.name, row.integrated, ClipLoudness.gainText(row.gainDB),
                 row.newVolume * 100))
}
if let quiet = plan.first(where: { $0.name == "录音 B" }) {
    check(near(quiet.gainDB, 6.02, 0.6), "B 补约 6 dB", String(format: "%.2f", quiet.gainDB))
    check(!quiet.isClamped, "6 dB 不顶上限")
} else {
    check(false, "找到录音 B 的方案")
}

let applied = await MainActor.run { app.applyClipLoudnessPlan() }
check(applied == 2, "应用了两个片段", "\(applied)")

let quietVolume = await MainActor.run { () -> Double in
    app.timeline.first { $0.id == quietItem.id }?.properties.volume ?? -1
}
print(String(format: "     B 的音量现在是 %.2f", quietVolume))
check(quietVolume > 1.5, "B 的音量被抬上去了", String(format: "%.2f", quietVolume))

// ═══════════════════════════════════════════════
print("\n=== 3. 对齐后导出 ===")
// ═══════════════════════════════════════════════

let alignedTimeline = await MainActor.run { app.timeline }
let alignedURL = URL(fileURLWithPath: "\(root)/aligned.mp4")
try? FileManager.default.removeItem(at: alignedURL)
do {
    try await VideoExporter.shared.export(items: alignedTimeline, settings: settings,
                                          to: alignedURL) { _, _ in }
    let pcm = await readPCM(alignedURL)
    let a = windowRMS(pcm, from: 0.4, to: 1.6)
    let b = windowRMS(pcm, from: 2.4, to: 3.6)
    print(String(format: "     A %.4f · B %.4f · 差 %.2f dB", a, b, db(b) - db(a)))
    check(near(db(b) - db(a), 0, 0.6), "两段电平已经对齐",
          String(format: "%.2f dB", db(b) - db(a)))
    check(near(a / max(b, 1e-9), 1.0, 0.07), "比值接近 1", String(format: "%.3f", a / max(b, 1e-9)))
} catch {
    check(false, "对齐后导出失败：\(error.localizedDescription)")
}

// ═══════════════════════════════════════════════
print("\n=== 4. 对齐到固定目标 ===")
// ═══════════════════════════════════════════════

await MainActor.run { app.beginClipLoudnessAlign() }
spins = 0
while spins < 300 {
    let done = await MainActor.run { !app.measuringClipLoudness }
    if done { break }
    try? await Task.sleep(nanoseconds: 80_000_000)
    spins += 1
}
await MainActor.run { app.updateClipLoudnessTarget(.fixed(-16)) }
let fixedPlan = await MainActor.run { app.clipLoudnessPlan }
check(fixedPlan.count == 2, "切目标后仍有方案", "\(fixedPlan.count)")
if let a = fixedPlan.first(where: { $0.name == "录音 A" }) {
    print(String(format: "     A 现在 %.1f LUFS → %@", a.integrated,
                 ClipLoudness.gainText(a.gainDB)))
    check(a.gainDB < 0, "已经够响的片段被压下来", String(format: "%.1f", a.gainDB))
} else {
    check(false, "找到录音 A 的方案")
}

try? FileManager.default.removeItem(at: liveURL)
print("\n结果：\(passed) 通过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
