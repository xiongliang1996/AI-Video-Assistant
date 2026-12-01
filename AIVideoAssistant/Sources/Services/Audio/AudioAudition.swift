//
//  AudioAudition.swift
//  音频前处理试听：把当前配方渲染成一小段，直接播出来听
//
//  为什么值得单独做：均衡 / 降噪 / 压缩 / 响度四栏调完，以前只能整片导出
//  才知道效果。口播素材动辄十几分钟，一轮「导出 → 听 → 再调」要好几分钟。
//  这里只渲染播放头往后 8 秒，参数一改就能重听。
//
//  两个刻意的取舍：
//  - **只渲染一小段**：降噪的噪声谱、响度的积分值都是按这 8 秒算的，和整片
//    统计出来的会有出入（响度尤其，安静段多的片子差零点几 LU 很正常）。
//    试听是为了听音色和动态，不是为了核对最终电平
//  - **走同一个 `AudioMastering.process`**：宁可慢一点，也不要出现「试听好听、
//    导出难听」——两条链路一旦分家，迟早会对不上
//

import Foundation
import AVFoundation

enum AudioAudition {

    /// 默认试听多长。8 秒够听出降噪和压缩的差别，又不用等太久
    static let defaultSeconds: Double = 8

    struct Clip {
        var url: URL
        var duration: Double
    }

    /// 从 `start` 开始渲染 `seconds` 秒，跑完当前配方，写到临时 WAV。
    /// - Returns: nil 表示这段没有声音（或合成建不起来）
    static func render(items: [TimelineItem],
                       settings: ExportSettings,
                       start: Double,
                       seconds: Double = defaultSeconds) async -> Clip? {
        guard !items.isEmpty else { return nil }
        guard let build = try? await CompositionBuilder.build(items: items,
                                                              renderSize: settings.resolution.size,
                                                              fps: settings.fps,
                                                              fillMode: settings.fillMode) else {
            return nil
        }

        let total = build.duration
        guard total.isFinite, total > 0.1 else { return nil }

        // 播放头贴着片尾时往前退一点，否则渲染出一段空的
        let from = min(max(0, start), max(0, total - 1))
        let length = min(max(1, seconds), total - from)
        guard length > 0.5 else { return nil }

        let range = CMTimeRange(start: CompositionBuilder.cmt(from),
                                duration: CompositionBuilder.cmt(length))
        guard let pcm = try? await AudioMastering.renderPCM(composition: build.composition,
                                                            audioMix: build.audioMix,
                                                            timeRange: range) else {
            return nil
        }

        var samples = pcm.samples
        let recipe = AudioMastering.Recipe(settings: settings)
        if recipe.isActive {
            _ = await AudioMastering.process(&samples,
                                             sampleRate: pcm.sampleRate,
                                             channels: pcm.channels,
                                             recipe: recipe)
        }
        guard !samples.isEmpty else { return nil }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aiva-audition-\(UUID().uuidString).wav")
        do {
            try AudioMastering.writeWAV(samples: samples,
                                        sampleRate: pcm.sampleRate,
                                        channels: pcm.channels,
                                        to: url)
        } catch {
            return nil
        }
        let duration = Double(samples.count) / Double(max(1, pcm.channels)) / pcm.sampleRate
        return Clip(url: url, duration: duration)
    }
}
