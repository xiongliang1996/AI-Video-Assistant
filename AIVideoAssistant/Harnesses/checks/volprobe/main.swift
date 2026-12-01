import Foundation
import AVFoundation

let rate = 48000.0
let dir = "/tmp/aiva-pip/volprobe"
let seconds = 4.0

func makeVideo() throws -> URL {
    let url = URL(fileURLWithPath: "\(dir)/plate.mov")
    try? FileManager.default.removeItem(at: url)
    let w = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
        sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                      kCVPixelBufferWidthKey as String: 320,
                                      kCVPixelBufferHeightKey as String: 180])
    w.add(input); w.startWriting(); w.startSession(atSourceTime: .zero)
    for f in 0..<Int(seconds * 30) {
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        guard let b = pb else { continue }
        CVPixelBufferLockBaseAddress(b, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(b)!, width: 320, height: 180,
                            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        CVPixelBufferUnlockBaseAddress(b, [])
        while !input.isReadyForMoreMediaData { usleep(2000) }
        adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    w.finishWriting { sem.signal() }
    while sem.wait(timeout: .now()) == .timedOut { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    return url
}

func makeTone(_ name: String, amplitude: Double, secs: Double) throws -> URL {
    let url = URL(fileURLWithPath: "\(dir)/\(name).caf")
    try? FileManager.default.removeItem(at: url)
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
    let frames = AVAudioFrameCount(secs * rate)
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
    reader.add(out); reader.startReading()
    var all: [Float] = []
    while let sb = out.copyNextSampleBuffer() {
        guard let blk = CMSampleBufferGetDataBuffer(sb) else { continue }
        let len = CMBlockBufferGetDataLength(blk)
        var p: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(blk, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &p)
        guard let p else { continue }
        let n = len / MemoryLayout<Float>.size
        p.withMemoryRebound(to: Float.self, capacity: n) { all.append(contentsOf: UnsafeBufferPointer(start: $0, count: n)) }
    }
    return all
}

func rms(_ s: [Float], _ a: Double, _ b: Double) -> Double {
    let n = s.count / 2
    let lo = max(0, min(n, Int(a * rate))), hi = max(lo, min(n, Int(b * rate)))
    guard hi > lo else { return 0 }
    var sum = 0.0
    for i in lo..<hi { let v = Double(s[i * 2]); sum += v * v }
    return sqrt(sum / Double(hi - lo))
}

var fails = 0
var total = 0
func check(_ label: String, _ actual: Double, _ expected: Double, _ tol: Double = 0.004) {
    total += 1
    let ok = abs(actual - expected) <= tol
    if !ok { fails += 1 }
    print(String(format: "  %@ %@ 实测 %.4f · 期望 %.4f", ok ? "✅" : "❌", label, actual, expected))
}

let video = try makeVideo()
let t1 = try makeTone("a", amplitude: 0.25, secs: 2)
let t2 = try makeTone("b", amplitude: 0.25, secs: 2)

var v = TimelineItem(type: .video, name: "v", startTime: 0, duration: seconds, assetURL: video)
v.properties.volume = 0

var s = ExportSettings(resolution: .r720p, fps: 30, format: .mp4, quality: .high)
s.loudness = .off; s.denoise = .off

let base = 0.25 / 2.0.squareRoot()

// ============ 场景 1：相邻两段，音量 100% / 200% ============
print("=== 1. 相邻两段恒定音量（A 100% / B 200%）===")
var a = TimelineItem(type: .audio, name: "A", startTime: 0, duration: 2, assetURL: t1)
a.properties.volume = 1.0; a.properties.fadeIn = 0; a.properties.fadeOut = 0
var b = TimelineItem(type: .audio, name: "B", startTime: 2, duration: 2, assetURL: t2)
b.properties.volume = 2.0; b.properties.fadeIn = 0; b.properties.fadeOut = 0

let out1 = URL(fileURLWithPath: "\(dir)/two.mp4")
try? FileManager.default.removeItem(at: out1)
try await VideoExporter.shared.export(items: [v, a, b], settings: s, to: out1) { _, _ in }
let pcm1 = await readPCM(out1)
check("A 段 (0.4-1.6)", rms(pcm1, 0.4, 1.6), base * 1.0)
check("B 段 开头 (2.05-2.3)", rms(pcm1, 2.05, 2.3), base * 2.0)
check("B 段 边界后 30ms 已到位 (2.03-2.05)", rms(pcm1, 2.03, 2.05), base * 2.0)
check("B 段 中段 (2.6-3.0)", rms(pcm1, 2.6, 3.0), base * 2.0)
check("B 段 结尾 (3.7-3.95)", rms(pcm1, 3.7, 3.95), base * 2.0)
print("--- 场景 1 边界波形（5ms 窗）---")
var tb = 1.98
while tb < 2.08 {
    print(String(format: "    %.3f-%.3f  %.4f", tb, tb + 0.005, rms(pcm1, tb, tb + 0.005)))
    tb += 0.005
}

// ============ 场景 2：前段 200%，后段带音量包络从 25% 起 ============
print("=== 2. 前段 200% + 后段包络（起点 25% → 100%）===")
var a2 = TimelineItem(type: .audio, name: "A", startTime: 0, duration: 2, assetURL: t1)
a2.properties.volume = 2.0; a2.properties.fadeIn = 0; a2.properties.fadeOut = 0
var b2 = TimelineItem(type: .audio, name: "B", startTime: 2, duration: 2, assetURL: t2)
b2.properties.volume = 1.0; b2.properties.fadeIn = 0; b2.properties.fadeOut = 0
b2.properties.keyframes[AnimatableProperty.volume.rawValue] = [
    Keyframe(time: 0, value: 0.25),
    Keyframe(time: 2, value: 1.0)
]

let out2 = URL(fileURLWithPath: "\(dir)/env.mp4")
try? FileManager.default.removeItem(at: out2)
try await VideoExporter.shared.export(items: [v, a2, b2], settings: s, to: out2) { _, _ in }
let pcm2 = await readPCM(out2)
check("A 段 (0.4-1.6)", rms(pcm2, 0.4, 1.6), base * 2.0)
// 0.25 → 1.0 线性 2 秒：t=2.1 处 0.2875，t=3.0 处 0.625
check("B 段 开头 (2.05-2.15)", rms(pcm2, 2.05, 2.15), base * 0.29375, 0.006)
check("B 段 中点 (2.95-3.05)", rms(pcm2, 2.95, 3.05), base * 0.625, 0.006)
check("B 段 结尾 (3.85-3.95)", rms(pcm2, 3.85, 3.95), base * 0.98125, 0.006)

// ============ 场景 3：前段 200%，后段带 0.5s 淡入 ============
print("=== 3. 前段 200% + 后段淡入 0.5s ===")
var a3 = TimelineItem(type: .audio, name: "A", startTime: 0, duration: 2, assetURL: t1)
a3.properties.volume = 2.0; a3.properties.fadeIn = 0; a3.properties.fadeOut = 0
var b3 = TimelineItem(type: .audio, name: "B", startTime: 2, duration: 2, assetURL: t2)
b3.properties.volume = 1.0; b3.properties.fadeIn = 0.5; b3.properties.fadeOut = 0

let out3 = URL(fileURLWithPath: "\(dir)/fade.mp4")
try? FileManager.default.removeItem(at: out3)
try await VideoExporter.shared.export(items: [v, a3, b3], settings: s, to: out3) { _, _ in }
let pcm3 = await readPCM(out3)
check("A 段 (0.4-1.6)", rms(pcm3, 0.4, 1.6), base * 2.0)
// AVFoundation 会把增益跳变平滑掉（约 30-50 ms，防爆音），所以淡入的第一窗
// 从 2.06 起算：此时平滑已经收尾，读到的就是真正的淡入曲线。
check("B 段 淡入 (2.06-2.10)", rms(pcm3, 2.06, 2.10), base * 0.16, 0.004)
check("B 段 淡入中 (2.2-2.3)", rms(pcm3, 2.2, 2.3), base * 0.5, 0.01)
check("B 段 淡入后 (2.7-3.5)", rms(pcm3, 2.7, 3.5), base * 1.0)

// 细粒度诊断：场景 3 的过渡段
print("--- 场景 3 波形（5ms 窗）---")
var t = 1.94
while t < 2.14 {
    print(String(format: "    %.3f-%.3f  %.4f", t, t + 0.005, rms(pcm3, t, t + 0.005)))
    t += 0.005
}

print("\n结果：\(total - fails) 通过 / \(fails) 失败")
exit(fails == 0 ? 0 : 1)
