//
//  VolumeEnvelope.swift
//  音量包络：把「音量关键帧」画成一条可以直接拖的线
//
//  为什么复用 `AnimatableProperty.volume` 的关键帧而不是新开一套字段：
//  渲染侧（`CompositionBuilder.applyVolume`）已经在按 `animationSamples(.volume)`
//  发逐段 ramp 了，属性面板也能打点。再存一份「包络点」必然和关键帧漂移——
//  两边各改一次，最后谁也说不清哪份在生效。所以这条线只是同一组关键帧的另一种画法。
//
//  几何全部是纯函数：时间线的拖拽手势在命令行里驱动不了（CGEvent 到不了 SwiftUI），
//  只能把「像素 ↔ 音量」「像素 ↔ 时间」「插点 / 删点」拆出来单独断言。
//

import Foundation
import CoreGraphics

enum VolumeEnvelope {

    /// 音量可调上限。和 `applyVolume` 里的 clamp 保持一致，否则拖到顶和渲染结果对不上
    static let maxVolume: Double = 2.0

    /// 上下留白：0 和上限都不贴边，否则线和片段边框糊在一起，看不出线在哪
    static let verticalInset: CGFloat = 6

    /// 拖拽时吸附到 0.02 的整数倍，避免拖出 0.8734 这种数
    static let step: Double = 0.02

    /// 判定「按在已有的点上」的容差（秒）
    static let timeTolerance: Double = 0.04

    // MARK: - 几何

    /// 音量 → 片段内 y（0 在顶部）
    static func y(forVolume volume: Double, height: CGFloat) -> CGFloat {
        let usable = max(0, height - verticalInset * 2)
        let clamped = min(max(volume, 0), maxVolume)
        let ratio = CGFloat(clamped / maxVolume)
        return height - verticalInset - usable * ratio
    }

    /// 片段内 y → 音量
    static func volume(forY y: CGFloat, height: CGFloat) -> Double {
        let usable = max(1, height - verticalInset * 2)
        let ratio = (height - verticalInset - y) / usable
        let value = Double(ratio) * maxVolume
        return min(max(value, 0), maxVolume)
    }

    /// 像素 → 片内时间（秒）
    static func time(forX x: CGFloat, width: CGFloat, duration: Double) -> Double {
        guard width > 0.5, duration > 0 else { return 0 }
        let ratio = Double(min(max(x, 0), width) / width)
        return min(max(ratio * duration, 0), duration)
    }

    /// 吸附到 step 的整数倍。`truncatingRemainder` 判整倍数会误判，用除法差判
    static func snapped(_ volume: Double) -> Double {
        let steps = (volume / step).rounded()
        return min(max(steps * step, 0), maxVolume)
    }

    /// 百分比文案：100% / 62% / 150%
    static func label(_ volume: Double) -> String {
        "\(Int((min(max(volume, 0), maxVolume) * 100).rounded()))%"
    }

    // MARK: - 折线

    /// 采样成折线（片段内坐标）。
    ///
    /// 不直接传 `ItemProperties` 是因为拖拽中要画的是草稿点，还没写回片段。
    /// 内部借用一份临时属性跑 `animationSamples`，保证画出来的线和渲染走同一条插值。
    static func polyline(points: [Keyframe],
                         baseVolume: Double,
                         duration: Double,
                         width: CGFloat,
                         height: CGFloat) -> [CGPoint] {
        guard width > 1, duration > 0.001 else { return [] }
        var props = ItemProperties()
        props.volume = baseVolume
        props.setKeyframes(points, for: .volume)
        let samples = props.animationSamples(.volume, duration: duration)
        if samples.count > 1 {
            return samples.map { sample in
                CGPoint(x: CGFloat(sample.time / duration) * width,
                        y: y(forVolume: sample.value, height: height))
            }
        }
        let flatY = y(forVolume: baseVolume, height: height)
        return [CGPoint(x: 0, y: flatY), CGPoint(x: width, y: flatY)]
    }

    /// 关键帧点在片段内坐标，画小圆点用
    static func handlePoints(_ points: [Keyframe],
                             duration: Double,
                             width: CGFloat,
                             height: CGFloat) -> [(id: UUID, point: CGPoint)] {
        guard width > 1, duration > 0.001 else { return [] }
        return points.map { frame in
            let x = CGFloat(min(max(frame.time / duration, 0), 1)) * width
            return (frame.id, CGPoint(x: x, y: y(forVolume: frame.value, height: height)))
        }
    }

    // MARK: - 增删

    /// 在某个时刻插入或更新一个点。
    /// 附近（±tolerance）已有就改它的值，而不是叠一个新点——否则一次拖拽会插出一串点
    static func upserting(_ points: [Keyframe],
                          at time: Double,
                          value: Double,
                          tolerance: Double = timeTolerance) -> [Keyframe] {
        var result = points
        let clamped = min(max(value, 0), maxVolume)
        if let index = result.firstIndex(where: { abs($0.time - time) <= tolerance }) {
            result[index].value = clamped
            result[index].time = max(0, time)
        } else {
            result.append(Keyframe(time: max(0, time), value: clamped))
        }
        return result.sorted { $0.time < $1.time }
    }

    /// 删掉离 `time` 最近、且在容差内的点。返回 nil 表示附近没有点
    static func removing(_ points: [Keyframe],
                         near time: Double,
                         tolerance: Double = timeTolerance * 1.6) -> [Keyframe]? {
        guard let nearest = points.min(by: { abs($0.time - time) < abs($1.time - time) }),
              abs(nearest.time - time) <= tolerance else { return nil }
        return points.filter { $0.id != nearest.id }
    }

    /// 有没有点落在 `time` 附近（双击删除前先判断，免得空双击把整段点清光）
    static func point(near time: Double,
                      in points: [Keyframe],
                      tolerance: Double = timeTolerance * 1.6) -> Keyframe? {
        points.min(by: { abs($0.time - time) < abs($1.time - time) })
            .flatMap { abs($0.time - time) <= tolerance ? $0 : nil }
    }
}
