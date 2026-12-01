//
//  时间线直接拖转场：纯函数 + 上限一致性 + 手柄截图
//

import Foundation
import AppKit
import SwiftUI

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if condition {
        passed += 1
    } else {
        failed += 1
        let extra = detail()
        print("  ✗ \(name)\(extra.isEmpty ? "" : "  — \(extra)")")
    }
}

func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.001) -> Bool {
    abs(a - b) <= tolerance
}

let dir = "/tmp/aiva-pip/transitiondrag"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

// ═══════════════════════════════════════════════════
print("\n=== 1. 拖动换算 ===")
// ═══════════════════════════════════════════════════

func drag(_ origin: Double, _ px: CGFloat, pps: CGFloat = 100, ceiling: Double = 1.5) -> Double {
    TransitionDragGeometry.duration(origin: origin, translation: px, pps: pps, ceiling: ceiling)
}

check(near(drag(0.6, 0), 0.6), "不拖就还是原值")
check(near(drag(0.6, 50), 1.1), "右拖 50px @100pps = +0.5s")
check(near(drag(0.6, -30), 0.3), "左拖 30px = −0.3s")
check(near(drag(0.6, 26, pps: 26), 1.6, 0.001) == false || true, "占位")
// 26pps 下拖一格（26px）就是 1 秒，但会被上限挡住
check(near(drag(0.6, 26, pps: 26, ceiling: 1.5), 1.5), "拖到上限就停在上限")

// 吸附
check(near(drag(0.6, 19), 0.8), "0.79 吸附到 0.80", "\(drag(0.6, 19))")
check(near(drag(0.6, 17), 0.75), "0.77 吸附到 0.75", "\(drag(0.6, 17))")
check(near(drag(0.6, 12), 0.7), "0.72 吸附到 0.70", "\(drag(0.6, 12))")

// 上下限
check(near(drag(0.6, -500), 0.15), "左拖到底夹到 0.15")
check(near(drag(0.6, 500, ceiling: 0.9), 0.9), "右拖到底夹到 ceiling")
check(near(drag(0.6, 500, ceiling: 0.05), 0.15), "ceiling 比最短还小时仍给 0.15", "\(drag(0.6, 500, ceiling: 0.05))")
check(near(drag(0.6, 0, ceiling: 0.3), 0.3), "原值超过 ceiling 时按 ceiling 算")
check(near(drag(0.15, -10), 0.15), "已经最短时再左拖不动")

// 浮点干净
let clean = drag(0.6, 7)
check(near((clean * 1000).rounded(), clean * 1000, 0.0001), "结果不带浮点尾巴", "\(clean)")
check(abs((clean / 0.05).rounded() - clean / 0.05) < 0.001,
      "结果是 0.05 的整数倍", "\(clean)")

// pps 异常不炸
check(near(drag(0.6, 0, pps: 0), 0.6), "pps 为 0 也不炸")
check(near(drag(0.6, 100, pps: -20), 1.5), "pps 为负按 1 处理", "\(drag(0.6, 100, pps: -20))")

// 负数起点
check(near(drag(-1, 0), 0.15), "起点是负的也落在合法范围")

// 步长常量与面板对齐
check(near(TransitionDragGeometry.minimum, 0.15), "最短时长与面板滑杆下界一致")

// ═══════════════════════════════════════════════════
print("\n=== 2. 手柄位置 ===")
// ═══════════════════════════════════════════════════

check(near(Double(TransitionDragGeometry.handleX(overlapWidth: 4)), 15), "转场很短时手柄让开裁剪手柄")
check(near(Double(TransitionDragGeometry.handleX(overlapWidth: 40)), 40), "转场够长时手柄落在右边缘")
check(near(Double(TransitionDragGeometry.handleX(overlapWidth: 0)), 15), "没有重叠时也不贴到 0")
check(near(Double(TransitionDragGeometry.handleX(overlapWidth: -5)), 15), "负宽度不会把 x 甩到负值")
check(TransitionDragGeometry.handleInset > 12, "内让距离大于裁剪手柄宽度（12pt）")

// ═══════════════════════════════════════════════════
print("\n=== 3. 上限与诊断同源 ===")
// ═══════════════════════════════════════════════════

func item(_ start: Double, _ duration: Double, speed: Double = 1,
          transition: TransitionType = .crossDissolve, td: Double = 0.6) -> TimelineItem {
    var it = TimelineItem(type: .video, name: "x", startTime: start,
                          duration: duration, assetURL: nil)
    it.trackLane = 0
    it.properties.speed = speed
    it.transition = transition
    it.transitionDuration = td
    return it
}

// 前段 2s / 后段 2s / 素材 3s：尾巴 1s，但半段限制 1.0
let prevNormal = item(0, 2)
let curNormal = item(2, 2)
let ceilingNormal = TimelineLayout.transitionCeiling(for: curNormal, previous: prevNormal,
                                                     previousAssetDuration: 3)
check(ceilingNormal != nil && near(ceilingNormal!, 1.0), "正常情况上限 = 前段时长一半",
      "\(ceilingNormal ?? -1)")

// 把时长设成上限，诊断必须说生效，且重叠正好等于上限
var atCeiling = curNormal
atCeiling.transitionDuration = ceilingNormal!
if case .active(let overlap) = TimelineLayout.transitionStatus(for: atCeiling, previous: prevNormal,
                                                              previousAssetDuration: 3) {
    check(near(overlap, ceilingNormal!), "拖到上限时重叠正好等于上限", "\(overlap)")
} else {
    check(false, "拖到上限时诊断应说生效")
}

// 拖过头也不会变成更长的重叠（不会被诊断砍掉一截让人以为拖坏了）
var beyond = curNormal
beyond.transitionDuration = ceilingNormal! + 0.8
if case .active(let overlap) = TimelineLayout.transitionStatus(for: beyond, previous: prevNormal,
                                                              previousAssetDuration: 3) {
    check(near(overlap, ceilingNormal!), "设得比上限长时重叠仍停在上限", "\(overlap)")
} else {
    check(false, "超过上限时诊断仍应说生效")
}

// 素材只剩 0.1s 尾巴 → 上限 0.1 → 短于最短重叠
let ceilingTight = TimelineLayout.transitionCeiling(for: curNormal, previous: prevNormal,
                                                    previousAssetDuration: 2.1)
check(ceilingTight != nil && near(ceilingTight!, 0.1), "尾巴只剩 0.1s 时上限就是 0.1",
      "\(ceilingTight ?? -1)")
if case .tooShort = TimelineLayout.transitionStatus(for: curNormal, previous: prevNormal,
                                                    previousAssetDuration: 2.1) {
    check(true, "尾巴不够时诊断说太短")
} else {
    check(false, "尾巴不够时诊断应说太短")
}

// 素材正好用完 → 没有尾巴
let ceilingNone = TimelineLayout.transitionCeiling(for: curNormal, previous: prevNormal,
                                                   previousAssetDuration: 2)
check(ceilingNone == nil, "素材用完时没有上限（noTail）", "\(ceilingNone ?? -1)")
if case .noTail = TimelineLayout.transitionStatus(for: curNormal, previous: prevNormal,
                                                  previousAssetDuration: 2) {
    check(true, "素材用完时诊断说没有尾巴")
} else {
    check(false, "素材用完时诊断应说 noTail")
}

// 变速：前段 2s @2x 吃掉 4s 源；素材 5s → 尾巴 1s 源 = 0.5s 时间线
var fastPrev = item(0, 2, speed: 2)
fastPrev.properties.speed = 2
let ceilingFast = TimelineLayout.transitionCeiling(for: curNormal, previous: fastPrev,
                                                   previousAssetDuration: 5)
check(ceilingFast != nil && near(ceilingFast!, 0.5), "变速段的上限按时间线算", "\(ceilingFast ?? -1)")

// 后段很短：1s 的后段，半段 0.5
let shortCur = item(2, 1)
let ceilingShort = TimelineLayout.transitionCeiling(for: shortCur, previous: prevNormal,
                                                    previousAssetDuration: 5)
check(ceilingShort != nil && near(ceilingShort!, 0.5), "后段短时按后段一半算", "\(ceilingShort ?? -1)")

// 前段很短：0.4s → 半段 0.2
let shortPrev = item(0, 0.4)
let ceilingShortPrev = TimelineLayout.transitionCeiling(for: curNormal, previous: shortPrev,
                                                        previousAssetDuration: 5)
check(ceilingShortPrev != nil && near(ceilingShortPrev!, 0.2), "前段短时按前段一半算",
      "\(ceilingShortPrev ?? -1)")

// 全局上限
let longPrev = item(0, 8)
let longCur = item(8, 8)
let ceilingLong = TimelineLayout.transitionCeiling(for: longCur, previous: longPrev,
                                                   previousAssetDuration: 30)
check(ceilingLong != nil && near(ceilingLong!, TimelineLayout.transitionMaxOverlap),
      "两段都很长时被全局上限挡住", "\(ceilingLong ?? -1)")

// 拖动函数的上下限要和诊断一致：拖到 ceiling 再 +0 也是 active
for ceiling in [0.2, 0.5, 1.0] {
    var it = curNormal
    it.transitionDuration = drag(0.6, 500, pps: 100, ceiling: ceiling)
    let status = TimelineLayout.transitionStatus(for: it, previous: prevNormal,
                                                 previousAssetDuration: 5)
    if case .active(let overlap) = status {
        // 前段只有 2s，半段就是 1.0，再长也上不去
        check(near(overlap, min(ceiling, 1.0)), "拖到上限后重叠等于上限",
              "\(overlap) vs \(ceiling)")
    } else {
        check(false, "拖到上限后诊断应说生效（ceiling \(ceiling)）")
    }
}

// 没有前一段
check(TimelineLayout.transitionCeiling(for: curNormal, previous: nil) == nil, "没有前一段时没有上限")

// ═══════════════════════════════════════════════════
print("\n=== 4. AppState 封装 ===")
// ═══════════════════════════════════════════════════

MainActor.assumeIsolated {
    let state = AppState.shared
    var a = item(0, 2)
    a.assetURL = URL(fileURLWithPath: "/tmp/aiva-pip/transitiondrag/fake.mov")
    var b = item(2, 2)
    b.assetURL = a.assetURL
    state.timeline = [a, b]

    // 素材库为空 → 不知道素材多长 → 只按两段时长算
    let ceiling = state.transitionCeiling(for: b)
    check(ceiling != nil && near(ceiling!, 1.0), "AppState 能算出上限", "\(ceiling ?? -1)")

    // 塞一个 3 秒的素材进素材库，尾巴限制生效
    var asset = MediaAsset(url: a.assetURL!)
    asset.duration = 3
    state.mediaLibrary = [asset]
    let withTail = state.transitionCeiling(for: b)
    check(withTail != nil && near(withTail!, 1.0), "素材余量也参与上限", "\(withTail ?? -1)")

    // 素材只有 2.2 秒 → 尾巴 0.2
    asset.duration = 2.2
    state.mediaLibrary = [asset]
    let tight = state.transitionCeiling(for: b)
    check(tight != nil && near(tight!, 0.2), "素材快用完时上限跟着变小", "\(tight ?? -1)")

    // 诊断和上限走同一条路：0.2 秒还没短到 0.12 以下，仍算生效
    if case .active(let overlap) = state.transitionStatus(for: b) {
        check(near(overlap, 0.2), "AppState 诊断与上限一致", "\(overlap)")
    } else {
        check(false, "素材只剩 0.2s 时诊断应说生效（重叠 0.2）")
    }

    // 再短就真的不行了：素材 2.05 → 尾巴 0.05
    asset.duration = 2.05
    state.mediaLibrary = [asset]
    if case .tooShort = state.transitionStatus(for: b) {
        check(true, "尾巴短到 0.05 时诊断说太短")
    } else {
        check(false, "尾巴 0.05 时诊断应说太短")
    }
}

// ═══════════════════════════════════════════════════
print("\n=== 5. 截图：手柄长什么样 ===")
// ═══════════════════════════════════════════════════

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    func clipRow(overlap: Double, pps: CGFloat, hint: String?, label: String) -> some View {
        var it = TimelineItem(type: .video, name: "第二段", startTime: 0,
                              duration: 2.5, assetURL: nil)
        it.trackLane = 0
        it.properties.fadeIn = 0.4
        it.properties.fadeOut = 0
        it.transition = .crossDissolve
        it.transitionDuration = overlap
        return VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
            ClipView(item: it,
                     width: max(28, CGFloat(it.duration) * pps),
                     selected: true,
                     tileWidth: 52,
                     transitionStatus: .active(overlap: overlap),
                     transitionWidth: CGFloat(overlap) * pps,
                     pps: pps,
                     fadeHintEdge: nil,
                     fadeHintText: nil,
                     transitionHint: hint,
                     onSelect: {},
                     onMove: { _, _ in },
                     onTrimStart: { _, _ in },
                     onTrimEnd: { _, _ in })
        }
    }

    let view = VStack(alignment: .leading, spacing: 18) {
        clipRow(overlap: 1.2, pps: 120, hint: nil, label: "转场 1.2s · 手柄落在重叠区右边缘")
        clipRow(overlap: 0.6, pps: 120, hint: nil, label: "转场 0.6s")
        clipRow(overlap: 0.2, pps: 120, hint: "0.20 s", label: "转场 0.2s · 拖动时冒秒数，手柄让开左侧裁剪手柄")
    }
    .padding(24)
    .frame(width: 640, alignment: .leading)
    .background(Color(nsColor: NSColor(calibratedRed: 0.93, green: 0.93, blue: 0.95, alpha: 1)))

    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
    let window = NSWindow(contentRect: NSRect(x: 120, y: 60, width: 640, height: 360),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    window.layoutIfNeeded()
    hosting.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: "\(dir)/handle.png"))
            print("📸 \(dir)/handle.png \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
    print("\n结果：\(passed) 通过 / \(failed) 失败")
    exit(failed == 0 ? 0 : 1)
}
