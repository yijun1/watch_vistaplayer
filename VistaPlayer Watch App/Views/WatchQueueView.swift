//
//  WatchQueueView.swift
//  VistaPlayer Watch App
//
//  播放队列面板 —— 从播放器右上角以 sheet 弹出：
//  - 顶部工具行：快退 15s / 快进 15s / 随机 / 循环（迁移自原 confirmationDialog）
//  - 队列列表：序号 + 文件名 + 格式/大小，当前项品牌橙高亮，点击跳播
//  - 断点操作：定位断点 / 从头重播
//
//  样式遵循 WatchTheme（黑底 + 白 8% 面板 + 品牌橙高亮），复刻 iOS 深色影院风。
//

import SwiftUI

struct WatchQueueView: View {
    @EnvironmentObject var appModel: WatchAppModel
    @EnvironmentObject var playlist: WatchPlaylistStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                header
                toolRow
                if playlist.orderedFiles.isEmpty {
                    emptyState
                } else {
                    ForEach(Array(playlist.orderedFiles.enumerated()), id: \.element.id) { index, file in
                        row(file: file, index: index)
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 6)
        }
        .background(WatchTheme.background.ignoresSafeArea())
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 6) {
            Label(L("播放队列"), systemImage: "list.bullet.rectangle")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textPrimary)
            Spacer()
            Text(String(format: L("%lld 首 · %@"), playlist.orderedFiles.count, playlist.filter.title))
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(WatchTheme.textSecondary)
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    // MARK: - 工具行（快进退 / 随机 / 循环）

    private var toolRow: some View {
        HStack(spacing: 6) {
            toolButton(icon: "gobackward.15", active: false) {
                appModel.player.seek(by: -15)
            }
            toolButton(icon: "goforward.15", active: false) {
                appModel.player.seek(by: 15)
            }
            toolButton(icon: "shuffle", active: appModel.settings.shuffleEnabled) {
                appModel.settings.shuffleEnabled.toggle()
            }
            toolButton(icon: loopIcon, active: appModel.settings.loopMode != .off) {
                cycleLoopMode()
            }
        }
        .padding(.horizontal, 4)
    }

    private func toolButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { /* no-op；命中测试交给 onTapGesture */ }) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? WatchTheme.accent : WatchTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(active ? WatchTheme.accent.opacity(0.18) : WatchTheme.panel)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(active ? WatchTheme.accent.opacity(0.5) : WatchTheme.panelStroke.opacity(0.5),
                                lineWidth: 0.5)
                )
                .contentShape(Rectangle())
                .onTapGesture { action() }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 队列行

    @ViewBuilder
    private func row(file: WatchMediaFile, index: Int) -> some View {
        let isCurrent = playlist.current?.id == file.id
        let isBad = appModel.integrity(of: file)?.status == .corrupted

        Button(action: { /* no-op */ }) {
            HStack(spacing: 8) {
                // 序号 / 当前播放指示
                ZStack {
                    if isCurrent {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(WatchTheme.accent)
                    } else {
                        Text("\(index + 1)")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(WatchTheme.textSecondary)
                            .monospacedDigit()
                    }
                }
                .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    Text((file.fileName as NSString).deletingPathExtension)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(isBad ? Color.red : (isCurrent ? WatchTheme.accent : WatchTheme.textPrimary))
                        .lineLimit(1)
                    Text("\((file.filePath as NSString).pathExtension.uppercased()) · \(file.formattedSize)")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(WatchTheme.textSecondary.opacity(0.8))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isCurrent ? WatchTheme.accent.opacity(0.10) : WatchTheme.panel.opacity(0.5))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isCurrent ? WatchTheme.accent.opacity(0.55) : WatchTheme.panelStroke.opacity(0.35),
                            lineWidth: isCurrent ? 0.9 : 0.5)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isBad else { return }
                if !isCurrent {
                    print("👆 [Queue] 点击跳播: \(file.fileName)")
                    appModel.play(file)
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(WatchTheme.accent)
            Text(L("队列为空"))
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textPrimary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    // MARK: - 循环模式

    private var loopIcon: String {
        switch appModel.settings.loopMode {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private func cycleLoopMode() {
        switch appModel.settings.loopMode {
        case .off: appModel.settings.loopMode = .all
        case .all: appModel.settings.loopMode = .one
        case .one: appModel.settings.loopMode = .off
        }
    }
}
