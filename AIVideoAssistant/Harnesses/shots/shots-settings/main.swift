//
//  设置面板：尺寸自适应 + 各页截图
//
//  原来写死 648×1000，比很多屏幕都高：系统把 sheet 压到屏幕高度，内容跟着被挤；
//  而 OpenAI 这种短页签又在下面留一大片空白。现在高度跟着页签内容走。
//

import SwiftUI
import AppKit

let dir = "/tmp/aiva-pip/shots-settings"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

var passed = 0
var failed = 0

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    if ok { passed += 1; print("  ✅ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
    else { failed += 1; print("  ❌ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
}

/// 用 SwiftUI 的 .sheet 弹出设置页，验证真实尺寸行为
struct SheetHost: View {
    let state: AppState
    @State private var show = true

    var body: some View {
        Color.clear
            .frame(width: 1180, height: 800)
            .sheet(isPresented: $show) {
                SettingsView(initialTab: 2).environmentObject(state)
            }
    }
}

/// 把 host 视图按它自己的尺寸画成 png
@MainActor
func snapshot(_ hosting: NSView, width: CGFloat, height: CGFloat, path: String) {    hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
    hosting.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: path))
        print("📸 \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }
}

var finished = false

Task { @MainActor in
    defer { finished = true }

    let state = AppState.shared
    // 预设指到临时目录，不碰真实配置
    let liveURL = URL(fileURLWithPath: "\(dir)/live-presets.json")
    try? FileManager.default.removeItem(at: liveURL)
    ExportPresetStore.overrideURL = liveURL

    let available = (NSScreen.main?.visibleFrame.height ?? 900) - 60
    print(String(format: "屏幕可用高度上限：%.0f", available))

    var heights: [String: CGFloat] = [:]

    let tabs: [(Int, String)] = [(0, "openai"), (1, "tts"), (2, "export"), (3, "about")]
    for (index, name) in tabs {
        let hosting = NSHostingView(rootView: SettingsView(initialTab: index)
            .environmentObject(state))
        hosting.frame = NSRect(x: 0, y: 0, width: 648, height: 420)
        hosting.layoutSubtreeIfNeeded()
        // 高度是量出来的（PreferenceKey），要给它一两帧
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        hosting.layoutSubtreeIfNeeded()

        let fit = hosting.fittingSize
        heights[name] = fit.height
        print("  \(name) 理想尺寸 \(Int(fit.width)) × \(Int(fit.height))")

        check(abs(fit.width - 648) < 1, "\(name) 宽度固定 648",
              String(format: "%.0f", fit.width))
        check(fit.height >= 320 && fit.height <= available + 1,
              "\(name) 高度在 320…屏幕可用高度之间",
              String(format: "%.0f ≤ %.0f", fit.height, available))

        snapshot(hosting, width: 648, height: fit.height,
                 path: "\(dir)/pane-\(name).png")
    }

    // 短页签不该留大片空白，长页签必须比它高
    if let openai = heights["openai"], let export = heights["export"] {
        check(openai < 520, "OpenAI 页不再留大片空白", String(format: "%.0f", openai))
        check(export > openai + 80, "导出页比 OpenAI 页高",
              String(format: "%.0f vs %.0f", export, openai))
        check(export <= available + 1, "导出页高度被屏幕封顶，超出部分靠滚动",
              String(format: "%.0f", export))
    } else {
        check(false, "拿到两页的高度")
    }

    // 以前那个 1000 高：必须确认现在没有哪一页还要 1000
    let allHeights = Array(heights.values)
    check(allHeights.allSatisfy { $0 < 1000 }, "没有页签还要求 1000 高",
          allHeights.map { String(format: "%.0f", $0) }.joined(separator: "/"))

    // 真的当成 sheet 挂到一个 800 高的父窗口上 —— 这才是用户看到的场景。
    // 导出页理想高度 866 > 800，旧写法（frame(height:)）会把底部按钮切掉。
    // 注意要走 SwiftUI 的 .sheet：NSHostingController.presentAsSheet 用的是
    // 最小尺寸，跟 app 里真实的尺寸逻辑不是一回事
    let parent = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1180, height: 800),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    parent.contentView = NSHostingView(rootView: SheetHost(state: state))
    parent.makeKeyAndOrderFront(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(2.2))

    if let sheet = parent.attachedSheet {
        let h = sheet.frame.height
        print(String(format: "  sheet 实际高度 %.0f（父窗口 800，理想 866）", h))
        check(h <= 801, "sheet 被父窗口压住了", String(format: "%.0f", h))
        check(h > 500, "压住之后没有塌成一坨", String(format: "%.0f", h))
        if let view = sheet.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                let path = "\(dir)/sheet-in-800.png"
                try? png.write(to: URL(fileURLWithPath: path))
                print("📸 \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
            }
        }
        parent.endSheet(sheet)
    } else {
        check(false, "sheet 挂上了")
    }
    parent.close()

    try? FileManager.default.removeItem(at: liveURL)
    print("\n结果：\(passed) 通过 / \(failed) 失败")
    exit(failed == 0 ? 0 : 1)
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
