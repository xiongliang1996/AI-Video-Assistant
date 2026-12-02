//
//  ClipLoudnessView.swift
//  片段响度对齐：把几条素材拉到同一响度
//

import SwiftUI

struct ClipLoudnessView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private var plan: [ClipLoudness.Plan] { appState.clipLoudnessPlan }

    /// 真正会动的那些（没声音的片段只是列出来给人看）
    private var applicable: [ClipLoudness.Plan] { ClipLoudness.applicable(plan) }

    private var targetBinding: Binding<ClipLoudness.Target> {
        Binding(
            get: { appState.clipLoudnessTarget },
            set: { appState.updateClipLoudnessTarget($0) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            divider
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    targetSection
                    divider
                    listSection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            divider
            footer
        }
        // 多一列「峰值 dBFS」，470 放不下完整的片段名
        .frame(width: 500, height: 396)
        .background(Theme.panel)
    }

    // MARK: 头

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("响度对齐")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
            Spacer()
            if appState.measuringClipLoudness {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.8)
            }
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(size: 22))
                .help("关闭")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var divider: some View {
        Rectangle().fill(Theme.line).frame(height: 1)
    }

    // MARK: 目标

    private var targetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("对齐到")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.text2)
                .padding(.top, 12)

            Picker("", selection: targetBinding) {
                Text("最响的片段").tag(ClipLoudness.Target.loudest)
                Text("−14 LUFS").tag(ClipLoudness.Target.fixed(-14))
                Text("−16 LUFS").tag(ClipLoudness.Target.fixed(-16))
                Text("−23 LUFS").tag(ClipLoudness.Target.fixed(-23))
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text("「最响的片段」只做相对校正，整体电平不动；选固定值则连整体一起拉过去。视频自带的声音一并计算")
                .font(.system(size: 10))
                .foregroundStyle(Theme.text3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 10)
    }

    // MARK: 列表

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if appState.measuringClipLoudness && plan.isEmpty {
                HStack(spacing: 6) {
                    Text("正在测各片段的响度…")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.text3)
                    Spacer()
                }
                .padding(.vertical, 20)
            } else if plan.isEmpty {
                Text("没有可对齐的片段")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text3)
                    .padding(.vertical, 20)
            } else {
                HStack {
                    Text("片段").font(.system(size: 10)).foregroundStyle(Theme.text3)
                        .padding(.leading, 28)
                    Spacer()
                    Text("当前").font(.system(size: 10)).foregroundStyle(Theme.text3)
                        .frame(width: 72, alignment: .trailing)
                    Text("峰值 dBFS").font(.system(size: 10)).foregroundStyle(Theme.text3)
                        .frame(width: 62, alignment: .trailing)
                    Text("增益").font(.system(size: 10)).foregroundStyle(Theme.text3)
                        .frame(width: 58, alignment: .trailing)
                    Text("音量").font(.system(size: 10)).foregroundStyle(Theme.text3)
                        .frame(width: 46, alignment: .trailing)
                }
                .padding(.top, 10)
                .padding(.bottom, 4)

                ForEach(plan) { row in
                    HStack(spacing: 6) {
                        // 图标占固定宽度，有没有图标的行名字都对齐
                        HStack(spacing: 2) {
                            if row.isVideo {
                                Image(systemName: "film")
                                    .font(.system(size: 8))
                                    .foregroundStyle(row.isSilent ? Theme.text3 : Theme.text2)
                                    .help("视频片段自带的声音")
                            }
                            if row.hasEnvelope {
                                Image(systemName: "waveform.path.ecg")
                                    .font(.system(size: 8))
                                    .foregroundStyle(Theme.accent)
                                    .help("这条有音量包络，整组关键帧会一起缩放")
                            }
                        }
                        .frame(width: 22, alignment: .leading)
                        Text(row.name)
                            .font(.system(size: 11))
                            .foregroundStyle(row.isSilent ? Theme.text3 : Theme.text)
                            .lineLimit(1)
                        Spacer()
                        Text(ClipLoudness.loudnessText(row.integrated))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Theme.text2)
                            .frame(width: 72, alignment: .trailing)
                        Text(ClipLoudness.peakText(row.predictedPeakDBFS))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(row.isSilent
                                             ? Theme.text3
                                             : (row.exceedsPeak ? Theme.warning : Theme.text2))
                            .frame(width: 62, alignment: .trailing)
                            .help(row.exceedsPeak
                                  ? "提完会超过 −1 dBFS，混音时可能削波"
                                  : "提完之后的真峰值")
                        Text(row.isSilent ? "—" : ClipLoudness.gainText(row.gainDB))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(row.isSilent
                                             ? Theme.text3
                                             : (row.gainDB >= 0 ? Theme.accent : Theme.text2))
                            .frame(width: 58, alignment: .trailing)
                        Text(String(format: "%.0f%%", row.newVolume * 100))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(row.isSilent
                                             ? Theme.text3
                                             : (row.isClamped ? Theme.warning : Theme.text2))
                            .frame(width: 46, alignment: .trailing)
                    }
                    .padding(.vertical, 4)

                    if row.exceedsPeak {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform.badge.exclamationmark")
                                .font(.system(size: 8))
                            Text("提完峰值到 \(ClipLoudness.peakText(row.predictedPeakDBFS)) dBFS，混音时可能削波")
                                .font(.system(size: 9.5))
                        }
                        .foregroundStyle(Theme.warning)
                        .padding(.leading, 14)
                        .padding(.bottom, 2)
                    }

                    if row.isClamped {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 8))
                            Text(String(format: "顶到音量上限，少提了 %.1f dB", row.lostDB))
                                .font(.system(size: 9.5))
                        }
                        .foregroundStyle(Theme.warning)
                        .padding(.leading, 14)
                        .padding(.bottom, 2)
                    }
                }
            }
        }
    }

    // MARK: 底

    private var footer: some View {
        HStack(spacing: 8) {
            Text(footerText)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.text3)
                .lineLimit(1)
            Spacer()
            Button("取消") { dismiss() }
                .buttonStyle(SoftButtonStyle(height: 26))
            Button {
                appState.applyClipLoudnessPlan()
            } label: {
                Text("应用")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(PrimaryButtonStyle(height: 26))
            .disabled(applicable.isEmpty || appState.measuringClipLoudness)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    private var footerText: String {
        guard !applicable.isEmpty else { return "" }
        let skipped = plan.count - applicable.count
        return skipped > 0
            ? "\(applicable.count) 个片段 · \(skipped) 个没声音已跳过"
            : "\(applicable.count) 个片段"
    }
}
