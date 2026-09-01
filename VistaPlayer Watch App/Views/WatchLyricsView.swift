//
//  WatchLyricsView.swift
//  VistaPlayer Watch App
//
//  全屏滚动歌词层（仅音频、且 WatchPlayerCore.lyrics 非空时可达）：
//    - 左上 ✕ / 单击画面任意处退出，回唱片舞台
//    - 当前行居中高亮（白 semibold），其余行弱化；随 player.position 滚动
//    - 首尾留白，保证第一行/最后一行都能滚到屏幕中央
//

import SwiftUI

struct WatchLyricsView: View {
    @EnvironmentObject private var player: WatchPlayerCore
    let onClose: () -> Void

    /// 当前高亮行下标（避免 position 每 0.5s 刷新触发重复 scrollTo 动画）
    @State private var currentIndexCompact: Int = -1

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(player.lyrics.enumerated()), id: \.offset) { idx, line in
                            Text(line.text)
                                .font(.system(size: idx == currentIndexCompact ? 14 : 12,
                                              weight: idx == currentIndexCompact ? .semibold : .regular))
                                .foregroundStyle(idx == currentIndexCompact ? Color.white : Color.white.opacity(0.45))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .id(idx)
                        }
                    }
                    .padding(.horizontal, 12)
                    // 首尾留白 ≈ 半屏，保证首行/末行可滚到中央
                    .padding(.vertical, 70)
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    scrollToCurrent(proxy: proxy, animated: false)
                }
                .onChange(of: player.position) { _, pos in
                    scrollToCurrent(proxy: proxy, animated: true, position: pos)
                }
            }

            // 左上：退出歌词（样式与视频全屏退出按钮一致）
            Button(action: { /* no-op */ }) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
                .onTapGesture { onClose() }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("歌词"))
            .padding(.top, 4)
            .padding(.leading, 8)
        }
        .contentShape(Rectangle())
        .onTapGesture { onClose() }
    }

    // MARK: - 滚动定位

    /// 二分查找 pos 所在的行（time <= pos 的最后一行），变化才滚动
    private func scrollToCurrent(proxy: ScrollViewProxy, animated: Bool,
                                 position: TimeInterval? = nil) {
        let lines = player.lyrics
        guard !lines.isEmpty else { return }
        let pos = position ?? player.position

        var lo = 0, hi = lines.count - 1, idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= pos { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        let target = max(idx, 0)
        guard target != currentIndexCompact else { return }
        currentIndexCompact = target

        if animated {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(target, anchor: .center)
            }
        } else {
            proxy.scrollTo(target, anchor: .center)
        }
    }
}
