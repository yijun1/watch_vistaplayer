//
//  WatchVolumeView.swift
//  VistaPlayer Watch App
//
//  音量调节面板 —— 点击播放页 🔊 按钮以 sheet 弹出：
//    - 数码表冠 1% 步进精调（by: 0.01 + 触觉反馈），交互对齐系统 Now Playing
//    - 大号百分比 + 扬声器图标（随档位变化）+ 品牌橙胶囊条
//    - 单「完成」按钮退出，无多级菜单，交互短暂高效
//
//  技术取舍（为什么不用 WKInterfaceVolumeControl）：
//    它只调节系统输出音量，且不回读数值 —— 既无法驱动本 App 双后端
//    （AVPlayer / FLACAudioPlayer）共用的 player.volume（App 级增益），
//    也做不到 1% 步进与百分比展示。这里直接绑定 player.volume，
//    调节对两条播放路由同时生效，且播放页音量图标实时联动。
//

import SwiftUI

struct WatchVolumeView: View {
    @EnvironmentObject private var player: WatchPlayerCore
    @Environment(\.dismiss) private var dismiss

    /// 表冠绑定值（0…1），与 player.volume 双向同步
    @State private var crownValue: Double = 1.0

    var body: some View {
        VStack(spacing: 10) {
            // 扬声器图标：随音量档位切换
            Image(systemName: volumeIcon)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(WatchTheme.accent)
                .frame(height: 32)

            // 大号百分比
            Text("\(Int((Double(player.volume) * 100).rounded()))%")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textPrimary)
                .monospacedDigit()

            // 胶囊音量条（品牌橙）
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule()
                        .fill(WatchTheme.accent)
                        .frame(width: geo.size.width * CGFloat(player.volume))
                }
            }
            .frame(height: 6)
            .padding(.horizontal, 16)

            Text(L("转动表冠调节"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(WatchTheme.textTertiary)

            Button(L("完成")) { dismiss() }
                .tint(WatchTheme.accent)
        }
        .padding(.top, 4)
        .background(WatchTheme.background.ignoresSafeArea())
        .focusable(true)
        // 1% 精度：by: 0.01，带步进触觉反馈
        .digitalCrownRotation(
            $crownValue,
            from: 0.0,
            through: 1.0,
            by: 0.01,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onAppear {
            crownValue = Double(player.volume)
        }
        .onChange(of: crownValue) { _, v in
            player.setVolume(v)
        }
        // 外部改动音量（未来 Now Playing 等入口）→ 回同步表冠位置
        .onChange(of: player.volume) { _, v in
            let d = Double(v)
            if abs(d - crownValue) > 0.001 { crownValue = d }
        }
    }

    private var volumeIcon: String {
        let v = player.volume
        if v <= 0 { return "speaker.slash.fill" }
        if v < 0.34 { return "speaker.wave.1.fill" }
        if v < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}
