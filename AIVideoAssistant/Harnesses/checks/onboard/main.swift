//
//  v1.32.0 首次引导 / 空状态 / 隐私说明
//

import SwiftUI
import AppKit
import AVFoundation

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if condition { passed += 1 }
    else {
        failed += 1
        let extra = detail()
        print("  ✗ \(name)\(extra.isEmpty ? "" : "  — \(extra)")")
    }
}

let dir = "/tmp/aiva-pip/onboard"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let shotDir = "/tmp/aiva-pip/shots-onboard"
try? FileManager.default.createDirectory(atPath: shotDir, withIntermediateDirectories: true)

func render(_ rootView: some View, size: NSSize, path: String, title: String, settle: Double = 2.0) {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 80, width: size.width, height: size.height),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = title
    window.contentView = NSHostingView(rootView: rootView)
    window.makeKeyAndOrderFront(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(settle))
    if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            print("📸 \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
    window.close()
}

func makeTone(_ path: String, seconds: Double) -> URL {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let rate = 44100.0
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let file = try! AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    let data = buffer.floatChannelData![0]
    for index in 0..<Int(frames) {
        data[index] = Float(0.3 * sin(2 * .pi * 440 * Double(index) / rate))
    }
    try! file.write(from: buffer)
    return url
}

// ─────────────────────────────────────────────
print("\n【1】引导页内容")
// ─────────────────────────────────────────────
let pages = OnboardingContent.pages
check(pages.count == 3, "三页", "\(pages.count)")
check(pages.map(\.id) == [0, 1, 2], "id 从 0 连续", "\(pages.map(\.id))")
check(OnboardingContent.pageCount == pages.count, "pageCount 跟数组一致")
for page in pages {
    check(!page.title.isEmpty, "第 \(page.id) 页有标题")
    check(!page.body.isEmpty, "第 \(page.id) 页有正文")
    check(!page.icon.isEmpty, "第 \(page.id) 页有图标")
    check(page.bullets.count >= 2, "第 \(page.id) 页至少两条要点", "\(page.bullets.count)")
    check(page.bullets.allSatisfy { !$0.isEmpty }, "第 \(page.id) 页没有空要点")
    check(page.note.count >= 10, "第 \(page.id) 页有脚注", "\(page.note.count) 字")
    check(page.title.count <= 16, "第 \(page.id) 页标题不长到换行", "\(page.title.count) 字")
}
check(Set(pages.map(\.title)).count == 3, "三页标题不重复")

check(OnboardingContent.isLast(0) == false, "第一页不是最后一页")
check(OnboardingContent.isLast(2) == true, "第三页是最后一页")
check(OnboardingContent.clamp(-5) == 0, "越界向下夹到 0")
check(OnboardingContent.clamp(99) == 2, "越界向上夹到最后一页")
check(OnboardingContent.clamp(1) == 1, "正常值原样返回")

// ─────────────────────────────────────────────
print("\n【2】什么时候弹")
// ─────────────────────────────────────────────
check(OnboardingGate.currentVersion >= 1, "版本号从 1 起")
check(OnboardingGate.shouldPresent(stored: nil) == true, "全新安装要弹")
check(OnboardingGate.shouldPresent(stored: 0) == true, "记录为 0 要弹")
check(OnboardingGate.shouldPresent(stored: OnboardingGate.currentVersion) == false, "看过就不弹")
check(OnboardingGate.shouldPresent(stored: OnboardingGate.currentVersion + 3) == false,
      "记录比当前版本还新也不弹（降级安装）")

let suite = UserDefaults(suiteName: "aiva.onboard.test")!
suite.removePersistentDomain(forName: "aiva.onboard.test")
check(OnboardingGate.storedVersion(in: suite) == nil, "新 suite 里没有记录")
OnboardingGate.markSeen(in: suite)
check(OnboardingGate.storedVersion(in: suite) == OnboardingGate.currentVersion, "标记后写入当前版本")
check(OnboardingGate.shouldPresent(stored: OnboardingGate.storedVersion(in: suite)) == false,
      "标记后不再弹")
OnboardingGate.reset(in: suite)
check(OnboardingGate.storedVersion(in: suite) == nil, "重置后记录被清掉")
check(OnboardingGate.shouldPresent(stored: OnboardingGate.storedVersion(in: suite)) == true,
      "重置后又会弹")
suite.removePersistentDomain(forName: "aiva.onboard.test")

// ─────────────────────────────────────────────
print("\n【3】空时间线文案")
// ─────────────────────────────────────────────
let noMedia = EmptyTimelineHint.make(mediaCount: 0)
let hasMedia = EmptyTimelineHint.make(mediaCount: 4)
check(noMedia.title == "时间线还是空的", "两种情况的标题一样", noMedia.title)
check(noMedia.subtitle != hasMedia.subtitle, "副标题按素材库区分")
check(noMedia.subtitle.contains("素材库"), "素材库空时让人先去导素材", noMedia.subtitle)
check(hasMedia.subtitle.contains("拖到时间线"), "有素材时让人直接拖", hasMedia.subtitle)
check(noMedia.suggestsDemo == true, "没素材时建议先看示例")
check(hasMedia.suggestsDemo == false, "有素材时不再推示例")
check(noMedia != hasMedia, "两个状态不相等（Equatable 没写错）")

// ─────────────────────────────────────────────
print("\n【4】隐私说明")
// ─────────────────────────────────────────────
let sections = PrivacyContent.sections
check(sections.count == 4, "四条", "\(sections.count)")
check(!PrivacyContent.summary.isEmpty, "有摘要")
check(PrivacyContent.summary.contains("不上传"), "摘要说清素材不上传", PrivacyContent.summary)
for section in sections {
    check(!section.icon.isEmpty && !section.title.isEmpty && !section.body.isEmpty,
          "「\(section.title)」三段都齐")
    check(section.body.count >= 12, "「\(section.title)」不是一句话糊弄", "\(section.body.count) 字")
}
check(Set(sections.map(\.title)).count == sections.count, "标题不重复（id 靠标题）")
check(sections.contains { $0.body.contains("钥匙串") }, "提到密钥存钥匙串")
check(sections.contains { $0.body.contains("app.log") }, "提到日志文件在哪")

// ─────────────────────────────────────────────
print("\n【5】接进 AppState")
// ─────────────────────────────────────────────
// 备份项目目录：AppState.shared 会触发自动保存
let projects = ProjectStore.shared.directory
let backup = URL(fileURLWithPath: "\(dir)/projects-backup", isDirectory: true)
try? FileManager.default.removeItem(at: backup)
try? FileManager.default.copyItem(at: projects, to: backup)

// 清掉真实 defaults 里的记录，模拟全新安装（这个功能本来就是新的，看一次是对的）
UserDefaults.standard.removeObject(forKey: OnboardingGate.defaultsKey)

var finished = false

Task { @MainActor in
    defer { finished = true }

    let state = AppState.shared
    check(state.showingOnboarding == false, "构造时不会同步弹（要等窗口上屏）")

    try? await Task.sleep(nanoseconds: 1_000_000_000)
    check(state.showingOnboarding == true, "全新安装 0.6 秒后自动弹引导")

    state.presentPrivacy()
    check(state.showingPrivacy == true, "能手动打开隐私说明")
    state.showingPrivacy = false

    // 关掉引导 = 标记已读
    OnboardingGate.markSeen()
    state.showingOnboarding = false
    check(OnboardingGate.shouldPresent(stored: OnboardingGate.storedVersion()) == false,
          "关掉后写入了已读记录")

    // 手动重看不能改已读记录
    state.presentOnboarding()
    check(state.showingOnboarding == true, "帮助菜单能重新打开引导")
    check(OnboardingGate.storedVersion() == OnboardingGate.currentVersion,
          "重看没有把记录改掉")
    state.showingOnboarding = false

    // 空时间线的提示跟着素材库走
    check(state.mediaLibrary.isEmpty, "测试环境素材库是空的")
    check(state.emptyTimelineHint.suggestsDemo == true, "素材库空 → 建议看示例")

    // ─────────────────────────────────────────
    print("\n【6】截图")
    // ─────────────────────────────────────────
    render(OnboardingView(initialPage: 0).environmentObject(state),
           size: NSSize(width: 600, height: 366),
           path: "\(shotDir)/page1.png", title: "引导 · 第 1 页")

    render(OnboardingView(initialPage: 1).environmentObject(state),
           size: NSSize(width: 600, height: 366),
           path: "\(shotDir)/page2.png", title: "引导 · 第 2 页")

    render(OnboardingView(initialPage: 2).environmentObject(state),
           size: NSSize(width: 600, height: 366),
           path: "\(shotDir)/page3.png", title: "引导 · 第 3 页")

    render(PrivacyView(),
           size: NSSize(width: 540, height: 392),
           path: "\(shotDir)/privacy.png", title: "隐私说明")

    // 空时间线：整窗截一张，看提示在时间线里的位置
    state.timeline = []
    state.selectedItemIDs = []
    state.currentTime = 0
    render(EditorView().environmentObject(state),
           size: NSSize(width: 1180, height: 760),
           path: "\(shotDir)/empty-timeline.png", title: "空时间线",
           settle: 3.0)

    // 素材库有东西时的另一版文案
    let tone = makeTone("\(dir)/bgm.wav", seconds: 6)
    state.mediaLibrary = [MediaAsset(url: tone)]
    check(state.emptyTimelineHint.suggestsDemo == false, "素材库有素材 → 不再推示例")
    render(EditorView().environmentObject(state),
           size: NSSize(width: 1180, height: 760),
           path: "\(shotDir)/empty-timeline-hasmedia.png", title: "空时间线 · 有素材",
           settle: 3.0)

    // 还原项目目录
    try? FileManager.default.removeItem(at: projects)
    try? FileManager.default.copyItem(at: backup, to: projects)
    check(FileManager.default.fileExists(atPath: projects.path), "项目目录已还原")

    print("\n结果：\(passed) 通过 / \(failed) 失败")
    // 显式退出：让 NSHostingView / AVFoundation 在进程结束时释放会 segfault，
    // 退出码会变成 139，看起来像测试失败
    exit(failed > 0 ? 1 : 0)
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
