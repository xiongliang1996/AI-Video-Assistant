import Foundation
import AppKit

var passed = 0
var failed = 0

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    if ok { passed += 1; print("  ✅ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
    else { failed += 1; print("  ❌ \(name)\(detail.isEmpty ? "" : "  [\(detail)]")") }
}

func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }

let tmp = "/tmp/aiva-pip/envelope"
try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
let H: CGFloat = 36

// ─────────────────────────────────────────────
print("\n【1】音量 ↔ 像素")
// ─────────────────────────────────────────────
do {
    // 0 在底部内让线，上限在顶部内让线
    let yZero = VolumeEnvelope.y(forVolume: 0, height: H)
    let yMax = VolumeEnvelope.y(forVolume: VolumeEnvelope.maxVolume, height: H)
    check(near(Double(yZero), Double(H - 6), 0.01), "音量 0 落在底部内让线", "\(yZero)")
    check(near(Double(yMax), 6, 0.01), "音量上限落在顶部内让线", "\(yMax)")

    // 1.0 正好在中间
    let yOne = VolumeEnvelope.y(forVolume: 1.0, height: H)
    check(near(Double(yOne), Double(H / 2), 0.01), "100% 在片段垂直中线", "\(yOne)")

    // 往返
    for value in [0.0, 0.25, 0.5, 1.0, 1.4, 2.0] {
        let y = VolumeEnvelope.y(forVolume: value, height: H)
        let back = VolumeEnvelope.volume(forY: y, height: H)
        check(near(back, value, 0.001), "往返 \(value)", String(format: "%.4f", back))
    }

    // 越界 clamp
    check(near(VolumeEnvelope.volume(forY: -50, height: H), 2.0, 0.001), "拖到顶之上夹到 2.0")
    check(near(VolumeEnvelope.volume(forY: 500, height: H), 0, 0.001), "拖到底之下夹到 0")

    // 换高度
    let y46 = VolumeEnvelope.y(forVolume: 1.0, height: 46)
    check(near(Double(y46), 23, 0.01), "高度 46 时 100% 仍在中间", "\(y46)")
}

// ─────────────────────────────────────────────
print("\n【2】像素 → 时间")
// ─────────────────────────────────────────────
do {
    check(near(VolumeEnvelope.time(forX: 0, width: 200, duration: 4), 0, 0.0001), "左端 = 0 秒")
    check(near(VolumeEnvelope.time(forX: 200, width: 200, duration: 4), 4, 0.0001), "右端 = 时长")
    check(near(VolumeEnvelope.time(forX: 100, width: 200, duration: 4), 2, 0.0001), "中点 = 一半")
    check(near(VolumeEnvelope.time(forX: -30, width: 200, duration: 4), 0, 0.0001), "越界左夹 0")
    check(near(VolumeEnvelope.time(forX: 900, width: 200, duration: 4), 4, 0.0001), "越界右夹时长")
    check(VolumeEnvelope.time(forX: 10, width: 0, duration: 4) == 0, "宽度为 0 不崩")
}

// ─────────────────────────────────────────────
print("\n【3】吸附与文案")
// ─────────────────────────────────────────────
do {
    check(near(VolumeEnvelope.snapped(0.8734), 0.88, 0.0001), "0.8734 吸到 0.88",
          "\(VolumeEnvelope.snapped(0.8734))")
    check(near(VolumeEnvelope.snapped(-0.3), 0, 0.0001), "负数夹到 0")
    check(near(VolumeEnvelope.snapped(2.7), 2, 0.0001), "超过上限夹到 2")

    check(VolumeEnvelope.label(1.0) == "100%", "100% 文案", VolumeEnvelope.label(1.0))
    check(VolumeEnvelope.label(0.62) == "62%", "62% 文案", VolumeEnvelope.label(0.62))
    check(VolumeEnvelope.label(1.5) == "150%", "150% 文案", VolumeEnvelope.label(1.5))
    check(VolumeEnvelope.label(0) == "0%", "0% 文案", VolumeEnvelope.label(0))
}

// ─────────────────────────────────────────────
print("\n【4】插点 / 删点")
// ─────────────────────────────────────────────
do {
    var points: [Keyframe] = []
    points = VolumeEnvelope.upserting(points, at: 1.0, value: 0.5)
    check(points.count == 1, "空数组插一个点", "\(points.count)")
    check(near(points[0].time, 1.0, 0.0001) && near(points[0].value, 0.5, 0.0001), "插点位置和值")

    // 同一位置再插：改值，不新增
    points = VolumeEnvelope.upserting(points, at: 1.01, value: 0.8)
    check(points.count == 1, "同位置改值不新增", "\(points.count)")
    check(near(points[0].value, 0.8, 0.0001), "值被更新", "\(points[0].value)")

    // 不同位置：新增并排序
    points = VolumeEnvelope.upserting(points, at: 3.0, value: 0.2)
    points = VolumeEnvelope.upserting(points, at: 0.2, value: 1.2)
    check(points.count == 3, "三个点", "\(points.count)")
    check(points[0].time < points[1].time && points[1].time < points[2].time, "按时间排序")

    // 删除
    if let remaining = VolumeEnvelope.removing(points, near: 1.02) {
        check(remaining.count == 2, "删掉中间那个", "\(remaining.count)")
        check(!remaining.contains { abs($0.time - 1.0) < 0.01 }, "删的是最近的那个")
    } else {
        check(false, "删点成功")
    }
    check(VolumeEnvelope.removing(points, near: 5.0) == nil, "附近没点返回 nil")

    // 查点
    check(VolumeEnvelope.point(near: 3.05, in: points) != nil, "能查到附近点")
    check(VolumeEnvelope.point(near: 1.9, in: points) == nil, "太远查不到")
}

// ─────────────────────────────────────────────
print("\n【5】折线")
// ─────────────────────────────────────────────
do {
    // 无关键帧：一条平线
    var props = ItemProperties()
    props.volume = 0.5
    let flat = VolumeEnvelope.polyline(points: [], baseVolume: props.volume,
                                       duration: 4, width: 200, height: H)
    check(flat.count == 2, "无关键帧返回两点", "\(flat.count)")
    check(near(Double(flat[0].y), Double(flat[1].y), 0.001), "平线两端等高")
    check(near(Double(flat[0].y), Double(VolumeEnvelope.y(forVolume: 0.5, height: H)), 0.001),
          "平线高度对应音量 0.5")

    // 两个关键帧：0.5 秒处 1.0 → 3 秒处 0.25
    let frames = [Keyframe(time: 0.5, value: 1.0), Keyframe(time: 3.0, value: 0.25)]
    let line = VolumeEnvelope.polyline(points: frames, baseVolume: 1.0,
                                       duration: 4, width: 200, height: H)
    check(line.count >= 2, "折线至少两点", "\(line.count)")
    check(near(Double(line.first!.x), 0, 0.5), "起点在左端")
    check(near(Double(line.last!.x), 200, 0.5), "终点在右端")

    // 0.5 秒处的 y 应该对应 1.0，3 秒处对应 0.25
    let at1 = line.min { abs($0.x - 25) < abs($1.x - 25) }!   // 0.5s = 25px
    check(near(Double(at1.y), Double(VolumeEnvelope.y(forVolume: 1.0, height: H)), 1.0),
          "0.5 秒处高度对应 100%", String(format: "%.1f", at1.y))
    let at3 = line.min { abs($0.x - 150) < abs($1.x - 150) }!  // 3s = 150px
    check(near(Double(at3.y), Double(VolumeEnvelope.y(forVolume: 0.25, height: H)), 1.0),
          "3 秒处高度对应 25%", String(format: "%.1f", at3.y))

    // 小音量在图下方（y 更大）
    check(at3.y > at1.y, "音量小 → 线更低")

    // 节点坐标
    let handles = VolumeEnvelope.handlePoints(frames, duration: 4, width: 200, height: H)
    check(handles.count == 2, "两个节点", "\(handles.count)")
    check(near(Double(handles[0].point.x), 25, 0.5), "第一个节点 x", "\(handles[0].point.x)")
    check(near(Double(handles[1].point.x), 150, 0.5), "第二个节点 x", "\(handles[1].point.x)")
}

// ─────────────────────────────────────────────
print("\n【6】AppState 写入")
// ─────────────────────────────────────────────
var finished = false

Task { @MainActor in
    defer { finished = true }

    let liveURL = URL(fileURLWithPath: "\(tmp)/live-presets.json")
    try? FileManager.default.removeItem(at: liveURL)
    ExportPresetStore.overrideURL = liveURL

    let app = AppState.shared

    // 造一个 4 秒的音频片段
    var item = TimelineItem(type: .audio, name: "测试音",
                            startTime: 0, duration: 4,
                            assetURL: URL(fileURLWithPath: "\(tmp)/fake.caf"))
    item.properties.volume = 1.0
    item.properties.fadeIn = 0
    item.properties.fadeOut = 0

    var project = app.currentProject
    project.settings = ExportSettings(resolution: .r720p)
    app.currentProject = project
    app.timeline = [item]
    item = app.timeline[0]

    // 新建一个点
    app.beginVolumeDraft(itemID: item.id, time: 1.0, volume: 0.5, grabbing: nil)
    check(app.volumeDraftItemID == item.id, "草稿挂到片段上")
    check(app.volumeDraftPoints.count == 1, "草稿里一个点", "\(app.volumeDraftPoints.count)")

    // 拖动改值
    app.updateVolumeDraft(time: 1.0, volume: 0.3)
    check(near(app.volumeDraftPoints[0].value, 0.3, 0.001), "拖拽改值",
          "\(app.volumeDraftPoints[0].value)")

    // 新建的点不跟着水平移动
    check(near(app.volumeDraftPoints[0].time, 1.0, 0.001), "新建点的时间不随拖动变")

    app.commitVolumeDraft()
    var saved = app.timeline.first { $0.id == item.id }!
    check(saved.properties.keyframes(for: .volume).count == 1, "提交后写进关键帧")
    check(near(saved.properties.keyframes(for: .volume)[0].value, 0.3, 0.001), "提交的值正确")
    check(app.volumeDraftItemID == nil, "提交后草稿清空")

    // 再加两个点
    app.beginVolumeDraft(itemID: item.id, time: 2.5, volume: 1.4, grabbing: nil)
    app.commitVolumeDraft()
    saved = app.timeline.first { $0.id == item.id }!
    check(saved.properties.keyframes(for: .volume).count == 2, "两个点",
          "\(saved.properties.keyframes(for: .volume).count)")

    // 抓取已有点：时间跟着走
    let grabID = saved.properties.keyframes(for: .volume)[1].id
    app.beginVolumeDraft(itemID: item.id, time: 3.2, volume: 0.9, grabbing: grabID)
    app.updateVolumeDraft(time: 3.5, volume: 0.9)
    app.commitVolumeDraft()
    saved = app.timeline.first { $0.id == item.id }!
    let moved = saved.properties.keyframes(for: .volume).first { $0.id == grabID }
    check(moved != nil, "抓取的点还在")
    check(near(moved?.time ?? 0, 3.5, 0.001), "抓取的点时间跟着拖动走", "\(moved?.time ?? -1)")

    // volumePoints 优先返回草稿
    app.beginVolumeDraft(itemID: item.id, time: 0.5, volume: 1.8, grabbing: nil)
    check(app.volumePoints(for: saved).count == 3, "拖拽中画的是草稿（含新点）",
          "\(app.volumePoints(for: saved).count)")
    app.cancelVolumeDraft()
    check(app.volumePoints(for: saved).count == 2, "取消后回到已提交的点")

    // 删单点（此时是 1.0 和 3.5 两个点，删 3.5 那个）
    app.removeVolumePoint(itemID: item.id, at: 3.5)
    saved = app.timeline.first { $0.id == item.id }!
    check(saved.properties.keyframes(for: .volume).count == 1, "删掉一个点",
          "\(saved.properties.keyframes(for: .volume).count)")

    // 清空
    app.clearVolumeEnvelope(itemID: item.id)
    saved = app.timeline.first { $0.id == item.id }!
    check(saved.properties.keyframes(for: .volume).isEmpty, "清空包络")

    print("\n结果：\(passed) 通过 / \(failed) 失败")
    if failed > 0 { exit(1) }
}

while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
