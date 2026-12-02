//
//  ClipLoudness.swift
//  片段级响度对齐：让几条素材听起来一样响
//
//  和「响度标准化」的分工：
//  - 响度标准化（AudioMastering）是**整条混音**拉到目标 LUFS，解决的是交付标准
//  - 这里是**片段之间**互相对齐，解决的是「这条口播录得轻、那条录得响」
//  两者可以叠加：先对齐片段，再整条拉到 −14，顺序上互不冲突。
//
//  两个容易踩的点：
//  - 片段可能带音量包络。此时 `properties.volume` 被关键帧盖住（`animatedValue`
//    在有关键帧时返回关键帧值），改 base volume 完全没效果。所以要把整组关键帧
//    一起乘上增益，形状保留、整体电平变了
//  - 增益不能无限放大。`applyVolume` 把音量夹在 0…2，超过 2 的部分会被削掉，
//    所以要提前算好「夹到顶之后实际能到多少」，并在界面上标出来
//
//  视频片段也在这里对齐：`CompositionBuilder.insertVideo` 会把片段自带的音轨插进
//  合成并施加同一个 `properties.volume`，所以测量和施加的路径对音频、视频完全一致。
//  唯一区别是视频可能压根没有音轨 —— 这种片段照样留一行（标「静音」），
//  不能悄悄从列表里消失，否则用户以为漏选了。
//

import Foundation
import AVFoundation

enum ClipLoudness {

    /// 测量得到的片段现状
    struct Sample: Identifiable, Hashable {
        var id: UUID { itemID }
        var itemID: UUID
        var name: String
        /// 积分响度（LUFS）。静音素材是 -infinity
        var integrated: Double
        var currentVolume: Double
        var hasEnvelope: Bool
        /// 是不是视频片段自带的声音（只影响界面上的图标）
        var isVideo: Bool = false
        /// 源片段的真峰值（dBFS，0 为满刻度）。没测到是 -infinity
        var peakDBFS: Double = -.infinity
    }

    /// 目标响度
    enum Target: Hashable {
        /// 对齐到这批片段里最响的那个（保留相对关系，只做相对校正）
        case loudest
        /// 统一到固定 LUFS
        case fixed(Double)
    }

    /// 一个片段要对齐成什么样
    struct Plan: Identifiable, Hashable {
        var id: UUID { itemID }
        var itemID: UUID
        var name: String
        var integrated: Double
        /// 要施加的增益（dB）
        var gainDB: Double
        /// 施加后片段的基础音量
        var newVolume: Double
        /// 增益被 0…2 的音量上限截掉了多少（dB）
        var lostDB: Double
        var hasEnvelope: Bool
        var isVideo: Bool = false
        /// 源片段的真峰值（dBFS）
        var peakDBFS: Double = -.infinity
        /// 提完之后的峰值（dBFS）。包络只会压低，所以这是上界
        var predictedPeakDBFS: Double = -.infinity

        var isClamped: Bool { lostDB > 0.05 }
        var isSilent: Bool { !integrated.isFinite }

        /// 提完会顶穿真峰值上限，混音时可能削波
        var exceedsPeak: Bool {
            predictedPeakDBFS.isFinite && predictedPeakDBFS > AudioMastering.peakCeiling
        }
    }

    /// 音量上限，和 `CompositionBuilder.applyVolume` 的 clamp 保持一致
    static let volumeCeiling: Double = 2.0
    /// 增益不超过这个量级。再大就是把「几乎静音」硬抬上来，只会把底噪放大
    static let gainCeilingDB: Double = 24

    // MARK: - 规划

    static func plan(samples: [Sample], target: Target) -> [Plan] {
        let measured = samples.filter { $0.integrated.isFinite }

        let goal: Double
        switch target {
        case .loudest:
            goal = measured.map(\.integrated).max() ?? 0
        case .fixed(let value):
            goal = value
        }

        return samples.map { sample in
            // 没声音的片段也留一行：用户选了它，就得看见「它在，只是没声音」，
            // 静默剔除会让人以为漏选。增益固定 0，应用时跳过
            guard sample.integrated.isFinite else {
                return Plan(itemID: sample.itemID,
                            name: sample.name,
                            integrated: sample.integrated,
                            gainDB: 0,
                            newVolume: sample.currentVolume,
                            lostDB: 0,
                            hasEnvelope: sample.hasEnvelope,
                            isVideo: sample.isVideo)
            }
            let rawGainDB = min(goal - sample.integrated, gainCeilingDB)
            let rawGain = pow(10, rawGainDB / 20)
            let desired = sample.currentVolume * rawGain
            let clamped = min(max(desired, 0), volumeCeiling)
            // 夹顶之后实际还能涨多少
            let actualDB = sample.currentVolume > 0.0001
                ? 20 * log10(max(clamped, 0.0001) / sample.currentVolume)
                : 0
            // 峰值跟着实际增益一起涨。包络只会往下压，所以这个值偏保守（上界）
            let predictedPeak = sample.peakDBFS.isFinite
                ? sample.peakDBFS + actualDB
                : -.infinity
            return Plan(itemID: sample.itemID,
                        name: sample.name,
                        integrated: sample.integrated,
                        gainDB: rawGainDB,
                        newVolume: clamped,
                        lostDB: max(0, rawGainDB - actualDB),
                        hasEnvelope: sample.hasEnvelope,
                        isVideo: sample.isVideo,
                        peakDBFS: sample.peakDBFS,
                        predictedPeakDBFS: predictedPeak)
        }
    }

    /// 真正要动的方案：没声音的片段跳过
    static func applicable(_ plan: [Plan]) -> [Plan] {
        plan.filter { !$0.isSilent }
    }

    /// 把方案落到片段上。有包络就整组关键帧一起乘，否则改基础音量
    static func apply(_ plan: Plan, to item: inout TimelineItem) {
        guard !plan.isSilent else { return }
        let ratio = item.properties.volume > 0.0001
            ? plan.newVolume / item.properties.volume
            : 1
        let points = item.properties.keyframes(for: .volume)
        if points.isEmpty {
            item.properties.volume = plan.newVolume
        } else {
            var scaled = points
            for index in scaled.indices {
                scaled[index].value = min(max(scaled[index].value * ratio, 0), volumeCeiling)
            }
            item.properties.setKeyframes(scaled, for: .volume)
            // 基础音量也跟着走，这样包络被清空后不会跳回旧电平
            item.properties.volume = plan.newVolume
        }
    }

    // MARK: - 测量

    /// 读片段对应区间的 PCM 并测积分响度。
    /// - Parameters:
    ///   - sourceStart: 源文件入点（秒）
    ///   - sourceDuration: 要读多长（源时间轴上的长度，已含变速）
    static func measure(url: URL,
                        sourceStart: Double,
                        sourceDuration: Double,
                        sampleRate: Double = 48000) async -> LoudnessMeter.Result? {
        guard sourceDuration > 0.05 else { return nil }
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let track = tracks.first else { return nil }

        // 优先用源采样率，避免多一次重采样；拿不到就按 48k
        let naturalRate = track.naturalTimeScale > 0
            ? Double(track.naturalTimeScale)
            : sampleRate
        let rate = naturalRate > 8000 ? naturalRate : sampleRate

        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0, sourceStart), preferredTimescale: 600),
            duration: CMTime(seconds: sourceDuration, preferredTimescale: 600)
        )
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 2
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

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
        reader.cancelReading()
        guard samples.count > 100 else { return nil }
        return LoudnessMeter.measure(samples: samples, sampleRate: rate, channels: 2)
    }

    /// 文案：−16.3 LUFS / 静音
    static func loudnessText(_ value: Double) -> String {
        value.isFinite ? String(format: "%.1f LUFS", value) : "静音"
    }

    /// 文案：+3.2 dB / −4.8 dB / 0.0 dB
    static func gainText(_ value: Double) -> String {
        let sign = value >= 0.005 ? "+" : (value <= -0.005 ? "−" : "")
        return String(format: "%@%.1f dB", sign, abs(value))
    }

    /// 文案：−1.2 / +0.4 / —（单位在表头里）
    static func peakText(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let text = String(format: "%.1f", value)
        return text.replacingOccurrences(of: "-", with: "−")
    }
}
