//
//  ExportPresets.swift
//  导出预设：一套分辨率 / 帧率 / 画质 / 画幅填充的组合
//
//  内置几套常用平台参数（横屏 1080p / 4K / 竖屏 / 方形），
//  用户也可以把当前设置存成自己的预设，存在
//  ~/Library/Application Support/AIVideoAssistant/export-presets.json。
//
//  内置预设用固定 UUID：这样「当前选中的是哪个预设」在重启后还对得上。
//

import Foundation

/// 预设里携带的音频前处理配方（均衡 → 降噪 → 压缩 → 响度）。
///
/// `noiseSample` 故意不进来：它记的是「这条时间线第几秒到第几秒是纯噪声」，
/// 换一条片子就完全失效，跨项目带着走只会把一段错的声音当噪声谱喂给降噪。
struct AudioRecipe: Codable, Hashable {
    var loudness: LoudnessTarget = .off
    var denoise: DenoiseLevel = .off
    var equalizer = EqualizerSettings()
    var compressor = CompressorSettings()

    static let plain = AudioRecipe()

    /// 有没有真正开启的环节。全关时预设等于「只存画面」
    var isActive: Bool {
        loudness != .off || denoise != .off || equalizer.enabled || compressor.enabled
    }

    func matches(_ settings: ExportSettings) -> Bool {
        loudness == settings.loudness
            && denoise == settings.denoise
            && equalizer == settings.equalizer
            && compressor == settings.compressor
    }

    /// 从当前导出设置里摘出音频那几项
    init(from settings: ExportSettings) {
        self.loudness = settings.loudness
        self.denoise = settings.denoise
        self.equalizer = settings.equalizer
        self.compressor = settings.compressor
    }

    init(loudness: LoudnessTarget = .off,
         denoise: DenoiseLevel = .off,
         equalizer: EqualizerSettings = EqualizerSettings(),
         compressor: CompressorSettings = CompressorSettings()) {
        self.loudness = loudness
        self.denoise = denoise
        self.equalizer = equalizer
        self.compressor = compressor
    }

    /// 一行摘要：降噪 中等 · 低切 80Hz · 压缩 4.0:1 · −14 LUFS
    var summary: String {
        var parts: [String] = []
        if denoise != .off { parts.append("降噪 \(denoise.label)") }
        if equalizer.enabled {
            var band: [String] = []
            if equalizer.lowCutHz > 0 { band.append("低切 \(Int(equalizer.lowCutHz))Hz") }
            if abs(equalizer.midGainDB) >= 0.05 {
                band.append("中频 \(EqualizerSettings.signed(equalizer.midGainDB))dB")
            }
            if abs(equalizer.highGainDB) >= 0.05 {
                band.append("高架 \(EqualizerSettings.signed(equalizer.highGainDB))dB")
            }
            parts.append(band.isEmpty ? "均衡" : "均衡 " + band.joined(separator: "/"))
        }
        if compressor.enabled {
            parts.append(String(format: "压缩 %.1f:1", compressor.ratio))
        }
        if loudness != .off { parts.append("\(loudness.shortLabel) LUFS") }
        return parts.isEmpty ? "原声" : parts.joined(separator: " · ")
    }

    /// 只列启用了哪几段：降噪 · 均衡 · 压缩 · −14。
    /// 预设标题行宽度有限，放完整摘要会被截成半句，反而看不出开了什么
    var compactSummary: String {
        var parts: [String] = []
        if denoise != .off { parts.append("降噪") }
        if equalizer.enabled { parts.append("均衡") }
        if compressor.enabled { parts.append("压缩") }
        if loudness != .off { parts.append(loudness.shortLabel) }
        return parts.joined(separator: " · ")
    }
}

struct ExportPreset: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var resolution: ExportResolution
    var fps: Int
    var quality: ExportQuality
    var format: ExportFormat
    var fillMode: ExportFillMode
    var isBuiltin: Bool
    /// 音频前处理配方。nil 表示这套预设只管画面，切过去不动音频（v1.46 及更早的行为）
    var audio: AudioRecipe?

    init(id: UUID = UUID(),
         name: String,
         resolution: ExportResolution,
         fps: Int = 30,
         quality: ExportQuality = .high,
         format: ExportFormat = .mp4,
         fillMode: ExportFillMode = .fit,
         isBuiltin: Bool = false,
         audio: AudioRecipe? = nil) {
        self.id = id
        self.name = name
        self.resolution = resolution
        self.fps = fps
        self.quality = quality
        self.format = format
        self.fillMode = fillMode
        self.isBuiltin = isBuiltin
        self.audio = audio
    }

    /// v1.47 之前存下的预设文件没有 audio 字段，缺了按「只管画面」处理
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        resolution = try c.decode(ExportResolution.self, forKey: .resolution)
        fps = (try? c.decodeIfPresent(Int.self, forKey: .fps)) ?? 30
        quality = (try? c.decodeIfPresent(ExportQuality.self, forKey: .quality)) ?? .high
        format = (try? c.decodeIfPresent(ExportFormat.self, forKey: .format)) ?? .mp4
        fillMode = (try? c.decodeIfPresent(ExportFillMode.self, forKey: .fillMode)) ?? .fit
        isBuiltin = (try? c.decodeIfPresent(Bool.self, forKey: .isBuiltin)) ?? false
        audio = try? c.decodeIfPresent(AudioRecipe.self, forKey: .audio)
    }

    var settings: ExportSettings {
        ExportSettings(resolution: resolution,
                       fps: fps,
                       format: format,
                       quality: quality,
                       fillMode: fillMode)
    }

    /// 一行摘要：1080×1920 · 30fps · 高 · 填满
    var summary: String {
        "\(resolution.label) · \(fps)fps · \(quality.rawValue) · \(fillMode.shortLabel)"
    }

    /// 竖屏 / 方形画幅给个角标提示
    var aspectLabel: String { resolution.aspectLabel }

    /// 只比「画面参数」。带了音频配方的预设才连音频一起比
    func matches(_ settings: ExportSettings) -> Bool {
        let samePicture = resolution == settings.resolution
            && fps == settings.fps
            && format == settings.format
            && quality == settings.quality
            && fillMode == settings.fillMode
        guard samePicture else { return false }
        guard let audio else { return true }
        return audio.matches(settings)
    }

    /// 带音频配方时，预设胶囊上多给一行说明
    var audioSummary: String? {
        guard let audio, audio.isActive else { return nil }
        return audio.summary
    }

    /// 标题行用的短版音频摘要
    var audioCompactSummary: String? {
        guard let audio, audio.isActive else { return nil }
        return audio.compactSummary
    }
}

enum ExportPresetLibrary {

    // 固定 id，重启后「当前预设」还认得出
    private static let id1080 = UUID(uuidString: "E1A00000-0000-4000-8000-000000000001")!
    private static let id4K = UUID(uuidString: "E1A00000-0000-4000-8000-000000000002")!
    private static let idVertical = UUID(uuidString: "E1A00000-0000-4000-8000-000000000003")!
    private static let idVerticalDraft = UUID(uuidString: "E1A00000-0000-4000-8000-000000000004")!
    private static let idSquare = UUID(uuidString: "E1A00000-0000-4000-8000-000000000005")!
    private static let id60fps = UUID(uuidString: "E1A00000-0000-4000-8000-000000000006")!
    private static let idTalkingHead = UUID(uuidString: "E1A00000-0000-4000-8000-000000000007")!

    /// 口播预设的音频配方：轻度降噪 + 80Hz 低切 + 温和压缩 + 网络响度。
    /// 低切去掉桌面共振和空调低频，压缩把说话的起伏收一收，
    /// 最后对齐 −14 是为了上传后不被平台二次压。
    static let talkingHeadAudio = AudioRecipe(
        loudness: .streaming,
        denoise: .medium,
        equalizer: EqualizerSettings(enabled: true, lowCutHz: 80),
        compressor: CompressorSettings(enabled: true, thresholdDB: -20, ratio: 3)
    )

    static let builtins: [ExportPreset] = [
        ExportPreset(id: id1080, name: "横屏 1080p",
                     resolution: .r1080p, fps: 30, quality: .high,
                     format: .mp4, fillMode: .fit, isBuiltin: true),
        ExportPreset(id: id4K, name: "横屏 4K",
                     resolution: .r4k, fps: 30, quality: .best,
                     format: .mp4, fillMode: .fit, isBuiltin: true),
        ExportPreset(id: idVertical, name: "竖屏 1080",
                     resolution: .vertical1080, fps: 30, quality: .high,
                     format: .mp4, fillMode: .fill, isBuiltin: true),
        ExportPreset(id: idVerticalDraft, name: "竖屏 720 草稿",
                     resolution: .vertical720, fps: 30, quality: .medium,
                     format: .mp4, fillMode: .fill, isBuiltin: true),
        ExportPreset(id: idSquare, name: "方形 1080",
                     resolution: .square1080, fps: 30, quality: .high,
                     format: .mp4, fillMode: .fill, isBuiltin: true),
        ExportPreset(id: id60fps, name: "横屏 60fps",
                     resolution: .r1080p, fps: 60, quality: .high,
                     format: .mp4, fillMode: .fit, isBuiltin: true),
        ExportPreset(id: idTalkingHead, name: "口播 1080p",
                     resolution: .r1080p, fps: 30, quality: .high,
                     format: .mp4, fillMode: .fit, isBuiltin: true,
                     audio: talkingHeadAudio)
    ]

    /// 当前设置正好等于某个预设时返回它。
    ///
    /// 带音频配方的优先：「口播 1080p」和「横屏 1080p」画面完全一样，
    /// 不先挑带音频的那套，用户切到口播后高亮会跳回横屏。
    static func matching(_ settings: ExportSettings,
                         in presets: [ExportPreset] = builtins) -> ExportPreset? {
        presets.first { $0.audio != nil && $0.matches(settings) }
            ?? presets.first { $0.matches(settings) }
    }

    /// 把用户输入的名字整理成可用的预设名：
    /// 去首尾空白、空名字给默认值、重名自动加序号
    static func sanitizedName(_ raw: String, avoiding existing: [ExportPreset]) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "我的预设" }
        if name.count > 24 { name = String(name.prefix(24)) }
        let taken = Set(existing.map(\.name))
        guard taken.contains(name) else { return name }
        var index = 2
        while taken.contains("\(name) \(index)") { index += 1 }
        return "\(name) \(index)"
    }

    /// 用当前设置生成一个自定义预设。`audio` 传 nil 表示只存画面
    static func makePreset(name: String,
                           settings: ExportSettings,
                           avoiding existing: [ExportPreset],
                           audio: AudioRecipe? = nil) -> ExportPreset {
        ExportPreset(name: sanitizedName(name, avoiding: existing),
                     resolution: settings.resolution,
                     fps: settings.fps,
                     quality: settings.quality,
                     format: settings.format,
                     fillMode: settings.fillMode,
                     isBuiltin: false,
                     audio: audio?.isActive == true ? audio : nil)
    }

    /// 同 id 覆盖，否则追加
    static func upserting(_ preset: ExportPreset, into presets: [ExportPreset]) -> [ExportPreset] {
        var result = presets
        if let index = result.firstIndex(where: { $0.id == preset.id }) {
            result[index] = preset
        } else {
            result.append(preset)
        }
        return result
    }

    static func removing(id: UUID, from presets: [ExportPreset]) -> [ExportPreset] {
        presets.filter { $0.id != id }
    }

    /// 内置 + 自定义
    static func all(custom: [ExportPreset]) -> [ExportPreset] {
        builtins + custom
    }
}

/// 自定义预设的落盘。`url` 参数留了注入口，测试可以写临时文件，不碰真实配置。
enum ExportPresetStore {
    /// 测试注入口：非 nil 时读写都走这里。
    /// 命令行 harness 跑在沙盒里，写不进 `~/Library/Application Support`，
    /// 不给这个口子就只能断言「内存里对」，落盘那一环测不到
    static var overrideURL: URL?

    static var fileURL: URL {
        if let overrideURL { return overrideURL }
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AIVideoAssistant/export-presets.json")
    }

    static func load(from url: URL? = nil) -> [ExportPreset] {
        let target = url ?? fileURL
        guard let data = try? Data(contentsOf: target) else { return [] }
        let presets = (try? JSONDecoder().decode([ExportPreset].self, from: data)) ?? []
        // 文件里混进内置预设时剔掉，免得出现两份同名预设
        return presets.filter { !$0.isBuiltin }
    }

    @discardableResult
    static func save(_ presets: [ExportPreset], to url: URL? = nil) -> Bool {
        let target = url ?? fileURL
        let custom = presets.filter { !$0.isBuiltin }
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(custom)
            try data.write(to: target, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
