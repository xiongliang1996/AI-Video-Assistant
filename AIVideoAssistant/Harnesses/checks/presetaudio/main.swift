import Foundation
import AppKit

var passed = 0
var failed = 0

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    if ok { passed += 1; print("  ✅ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
    else { failed += 1; print("  ❌ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
}

let tmp = "/tmp/aiva-pip/presetaudio"
try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)

// ─────────────────────────────────────────────
print("\n【1】AudioRecipe 摘要")
// ─────────────────────────────────────────────
do {
    let off = AudioRecipe()
    check(off.summary == "原声", "全关摘要", off.summary)
    check(!off.isActive, "全关 isActive 为假")

    var onlyDenoise = AudioRecipe()
    onlyDenoise.denoise = .medium
    check(onlyDenoise.summary == "降噪 中等", "只开降噪", onlyDenoise.summary)

    var full = AudioRecipe()
    full.denoise = .medium
    full.equalizer = EqualizerSettings(enabled: true, lowCutHz: 80)
    full.compressor = CompressorSettings(enabled: true, thresholdDB: -20, ratio: 3)
    full.loudness = .streaming
    check(full.summary == "降噪 中等 · 均衡 低切 80Hz · 压缩 3.0:1 · −14 LUFS",
          "四段全开摘要", full.summary)
    check(full.isActive, "四段全开 isActive")

    // 开了均衡但三段都归零：等于什么都没做，摘要只写「均衡」
    var emptyEQ = AudioRecipe()
    emptyEQ.equalizer = EqualizerSettings(enabled: true, lowCutHz: 0)
    check(emptyEQ.summary == "均衡", "均衡全零只写均衡", emptyEQ.summary)

    var mid = AudioRecipe()
    mid.equalizer = EqualizerSettings(enabled: true, lowCutHz: 0, midGainDB: 3)
    check(mid.summary == "均衡 中频 +3.0dB", "只有中频", mid.summary)

    var high = AudioRecipe()
    high.equalizer = EqualizerSettings(enabled: true, lowCutHz: 0, highGainDB: -2.5)
    check(high.summary == "均衡 高架 −2.5dB", "只有高架（负号用 U+2212）", high.summary)

    // 低切 + 中频 同时存在时用 / 分隔
    var combo = AudioRecipe()
    combo.equalizer = EqualizerSettings(enabled: true, lowCutHz: 100, midGainDB: 2)
    check(combo.summary == "均衡 低切 100Hz/中频 +2.0dB", "低切与中频并排", combo.summary)

    // 未 enabled 时即使有参数也不该出现在摘要里
    var disabled = AudioRecipe()
    disabled.equalizer = EqualizerSettings(enabled: false, lowCutHz: 80)
    check(disabled.summary == "原声", "均衡未启用时不算数", disabled.summary)
    check(!disabled.isActive, "均衡未启用 isActive 为假")
}

// ─────────────────────────────────────────────
print("\n【2】matches：有配方才约束音频")
// ─────────────────────────────────────────────
do {
    var pictureOnly = ExportPreset(name: "纯画面",
                                   resolution: .r1080p, fps: 30, quality: .high,
                                   format: .mp4, fillMode: .fit)
    var settings = pictureOnly.settings
    check(pictureOnly.matches(settings), "纯画面预设：参数一致就匹配")

    // 音频随便开，纯画面预设照样匹配
    settings.denoise = .strong
    settings.loudness = .broadcast
    check(pictureOnly.matches(settings), "纯画面预设：不约束音频")

    // 画面不一致就不匹配
    settings.resolution = .r4k
    check(!pictureOnly.matches(settings), "画面不一致不匹配")

    pictureOnly.audio = AudioRecipe(loudness: .streaming, denoise: .light)
    var matched = pictureOnly.settings
    matched.loudness = .streaming
    matched.denoise = .light
    check(pictureOnly.matches(matched), "带配方预设：画面 + 音频都一致才匹配")

    matched.denoise = .strong
    check(!pictureOnly.matches(matched), "带配方预设：音频不一致不匹配")

    // 音频一致但画面不一致
    matched = pictureOnly.settings
    matched.loudness = .streaming
    matched.denoise = .light
    matched.fps = 60
    check(!pictureOnly.matches(matched), "带配方预设：画面不一致不匹配")
}

// ─────────────────────────────────────────────
print("\n【3】matching 优先挑带音频的预设")
// ─────────────────────────────────────────────
do {
    let builtins = ExportPresetLibrary.builtins
    let talkingHead = builtins.first { $0.name == "口播 1080p" }
    check(talkingHead != nil, "内置里有「口播 1080p」")
    check(talkingHead?.audio != nil, "口播预设带音频配方")

    if let talkingHead {
        // 完整照抄口播预设的设置：应该命中口播，而不是画面相同的横屏 1080p
        var s = talkingHead.settings
        s.loudness = talkingHead.audio!.loudness
        s.denoise = talkingHead.audio!.denoise
        s.equalizer = talkingHead.audio!.equalizer
        s.compressor = talkingHead.audio!.compressor
        let hit = ExportPresetLibrary.matching(s, in: builtins)
        check(hit?.name == "口播 1080p", "口播设置命中口播预设", hit?.name ?? "nil")

        // 只把音频关掉：应该回到横屏 1080p
        var plain = talkingHead.settings
        plain.loudness = .off
        plain.denoise = .off
        plain.equalizer = EqualizerSettings()
        plain.compressor = CompressorSettings()
        let hit2 = ExportPresetLibrary.matching(plain, in: builtins)
        check(hit2?.name == "横屏 1080p", "纯画面设置命中横屏预设", hit2?.name ?? "nil")
    }
}

// ─────────────────────────────────────────────
print("\n【4】makePreset 与 includeAudio")
// ─────────────────────────────────────────────
do {
    var s = ExportSettings(resolution: .vertical1080, fps: 30, fillMode: .fill)

    // 全关的配方不该被存进去（存了也只会让预设永远匹配不上）
    let quiet = ExportPresetLibrary.makePreset(name: "空的", settings: s,
                                               avoiding: [], audio: AudioRecipe())
    check(quiet.audio == nil, "全关配方存成 nil")
    check(quiet.audioSummary == nil, "全关配方没有摘要")

    s.denoise = .medium
    s.loudness = .streaming
    let loud = ExportPresetLibrary.makePreset(name: "有声", settings: s,
                                              avoiding: [], audio: AudioRecipe(from: s))
    check(loud.audio != nil, "有内容的配方存进去")
    check(loud.audio?.denoise == .medium, "配方保留降噪档位")
    check(loud.audio?.loudness == .streaming, "配方保留响度目标")
    check(loud.audioSummary == "降噪 中等 · −14 LUFS", "audioSummary", loud.audioSummary ?? "nil")
    check(loud.audio?.equalizer.enabled == false, "没开的均衡不带上")

    // 不传 audio 参数（老调用方式）仍然只存画面
    let legacy = ExportPresetLibrary.makePreset(name: "老写法", settings: s, avoiding: [])
    check(legacy.audio == nil, "不传 audio 只存画面")
}

// ─────────────────────────────────────────────
print("\n【5】ExportPreset 编解码")
// ─────────────────────────────────────────────
do {
    // v1.46 及更早写下的预设文件没有 audio 字段。
    // 枚举的编码形式不确定，用真实编码后删掉 audio 键来构造老文件
    let fresh = ExportPreset(name: "旧预设", resolution: .r1080p, fps: 30,
                             quality: .high, format: .mp4, fillMode: .fit,
                             isBuiltin: false, audio: AudioRecipe(loudness: .streaming))
    if let data = try? JSONEncoder().encode([fresh]),
       var array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
        array[0].removeValue(forKey: "audio")
        if let stripped = try? JSONSerialization.data(withJSONObject: array),
           let decoded = try? JSONDecoder().decode([ExportPreset].self, from: stripped) {
            check(decoded.count == 1 && decoded[0].audio == nil, "缺 audio 字段解成 nil")
            check(decoded[0].name == "旧预设", "缺字段时其它字段照常")
        } else {
            check(false, "缺 audio 字段能解码")
        }
    } else {
        check(false, "构造老格式 JSON")
    }

    // 带音频往返
    let full = ExportPreset(name: "全的", resolution: .vertical1080, fps: 60,
                            quality: .best, format: .mov, fillMode: .fill,
                            isBuiltin: false, audio: ExportPresetLibrary.talkingHeadAudio)
    if let data = try? JSONEncoder().encode(full),
       let back = try? JSONDecoder().decode(ExportPreset.self, from: data) {
        check(back == full, "编解码往返完全一致")
        check(back.audio?.compressor.ratio == 3, "往返保留压缩比")
        check(back.audio?.equalizer.lowCutHz == 80, "往返保留低切")
    } else {
        check(false, "带音频往返")
    }
}

// ─────────────────────────────────────────────
print("\n【6】ExportPresetStore 落盘")
// ─────────────────────────────────────────────
do {
    let url = URL(fileURLWithPath: "\(tmp)/presets.json")
    try? FileManager.default.removeItem(at: url)

    var withAudio = ExportPresetLibrary.makePreset(
        name: "客户交付", settings: ExportSettings(resolution: .r1080p),
        avoiding: [], audio: AudioRecipe(loudness: .broadcast, denoise: .light))
    let plain = ExportPresetLibrary.makePreset(name: "只画面",
                                               settings: ExportSettings(resolution: .square1080),
                                               avoiding: [withAudio])

    check(ExportPresetStore.save([withAudio, plain], to: url), "保存成功")
    let loaded = ExportPresetStore.load(from: url)
    check(loaded.count == 2, "读回两条", "\(loaded.count)")
    check(loaded.first(where: { $0.name == "客户交付" })?.audio?.loudness == .broadcast,
          "读回带音频那条")
    check(loaded.first(where: { $0.name == "只画面" })?.audio == nil,
          "读回纯画面那条")

    // 文件里混进内置预设要剔掉
    check(ExportPresetStore.save(ExportPresetLibrary.builtins + [plain], to: url), "混入内置也能存")
    let filtered = ExportPresetStore.load(from: url)
    check(filtered.count == 1 && filtered[0].name == "只画面", "内置预设被剔掉",
          "\(filtered.count) 条")

    // 不存在的文件读回空数组
    check(ExportPresetStore.load(from: URL(fileURLWithPath: "\(tmp)/nope.json")).isEmpty,
          "文件不存在时读回空")
}

// ─────────────────────────────────────────────
print("\n【7】AppState 应用预设")
// ─────────────────────────────────────────────
var finished = false

Task { @MainActor in
    defer { finished = true }

    // 沙盒里写不进 Application Support，把预设文件指到临时目录，
    // 顺便保证这条测试不碰用户的真实配置
    let liveURL = URL(fileURLWithPath: "\(tmp)/live-presets.json")
    try? FileManager.default.removeItem(at: liveURL)
    ExportPresetStore.overrideURL = liveURL

    let app = AppState.shared
    let builtins = ExportPresetLibrary.builtins
    guard let talkingHead = builtins.first(where: { $0.name == "口播 1080p" }),
          let landscape = builtins.first(where: { $0.name == "横屏 1080p" }) else {
        check(false, "拿到内置预设")
        return
    }

    // 先摆一个「音频全关、但手动框了噪声段」的项目
    var project = app.currentProject
    project.settings = ExportSettings(resolution: .r1080p)
    project.settings.noiseSample = NoiseSample(start: 1.0, end: 2.0)
    app.currentProject = project

    app.applyExportPreset(talkingHead)
    var s = app.currentProject.settings
    check(s.loudness == .streaming, "口播：响度切到 −14", "\(s.loudness)")
    check(s.denoise == .medium, "口播：降噪切到中等", "\(s.denoise)")
    check(s.equalizer.enabled && s.equalizer.lowCutHz == 80, "口播：低切 80Hz")
    check(s.compressor.enabled && s.compressor.ratio == 3, "口播：压缩 3:1")
    check(s.noiseSample?.start == 1.0, "口播：手动噪声段保留")

    // 切到只存画面的横屏 1080p：音频前处理全部保留
    app.applyExportPreset(landscape)
    s = app.currentProject.settings
    check(s.loudness == .streaming, "切纯画面预设：响度保留")
    check(s.denoise == .medium, "切纯画面预设：降噪保留")
    check(s.equalizer.enabled, "切纯画面预设：均衡保留")
    check(s.compressor.enabled, "切纯画面预设：压缩保留")
    check(s.resolution == .r1080p && s.fps == 30, "切纯画面预设：画面切过去")

    // activeExportPreset 应该认出「口播」而不是画面相同的「横屏」
    app.applyExportPreset(talkingHead)
    check(app.activeExportPreset?.name == "口播 1080p", "当前预设识别为口播",
          app.activeExportPreset?.name ?? "nil")

    // 存预设：includeAudio = true
    let nameWithAudio = app.saveExportPreset(named: "带音频的", includeAudio: true)
    if let saved = app.exportPresets.first(where: { $0.name == nameWithAudio }) {
        check(saved.audio != nil, "includeAudio=true 存了音频")
        check(saved.audio?.denoise == .medium, "存下来的降噪是中等")
    } else {
        check(false, "存预设后能查到")
    }

    // 存预设：includeAudio = false
    let namePlain = app.saveExportPreset(named: "只画面的", includeAudio: false)
    if let saved = app.exportPresets.first(where: { $0.name == namePlain }) {
        check(saved.audio == nil, "includeAudio=false 不存音频")
    } else {
        check(false, "只画面预设能查到")
    }

    // 落盘验证：直接读文件，确认两个都在
    let onDisk = ExportPresetStore.load()
    check(onDisk.contains { $0.name == nameWithAudio && $0.audio != nil }, "落盘有带音频那条")
    check(onDisk.contains { $0.name == namePlain && $0.audio == nil }, "落盘有纯画面那条")

    // 清理这两条，别在配置里留垃圾
    for p in app.customExportPresets where p.name == nameWithAudio || p.name == namePlain {
        app.deleteExportPreset(p.id)
    }
    let after = ExportPresetStore.load()
    check(!after.contains { $0.name == nameWithAudio || $0.name == namePlain }, "清理干净")

    print("\n结果：\(passed) 通过 / \(failed) 失败")
    if failed > 0 { exit(1) }
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
