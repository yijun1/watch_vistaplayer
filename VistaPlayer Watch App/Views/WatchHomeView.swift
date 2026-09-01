//
//  WatchHomeView.swift
//  VistaPlayer Watch App
//
//  首页「播放」—— 借鉴汽水音乐主界面的极简深色风重做：
//    - 顶部品牌行（小 logo + VistaPlayer）
//    - 「继续播放」Hero 卡：最近一次有断点的文件，大封面 + 细进度条
//    - 「最近播放」极简列表：无重卡片边框，靠留白 / 细分隔线 / 排版层级
//    - 空态：单图标 + 引导文案，轻量居中
//
//  数据来源：WatchHistoryStore（按 lastPlayedAt 倒序，剔除磁盘已删除的文件）。
//

import SwiftUI

struct WatchHomeView: View {
    @EnvironmentObject var appModel: WatchAppModel
    @EnvironmentObject var playlist: WatchPlaylistStore
    /// 直接观察播放核心：position 每 0.5s 刷新，驱动首页进度条实时更新
    @EnvironmentObject var player: WatchPlayerCore
    @State private var showInfo: WatchMediaFile?

    /// 播放器当前加载的文件 id（仅当状态有效时）
    private var liveFileID: String? {
        switch player.state {
        case .idle, .ended, .error: return nil
        default: return player.currentFile?.id
        }
    }

    /// 最近播放项：history 里有断点记录的文件，按 lastPlayedAt 新→旧
    private var recentItems: [(file: WatchMediaFile, position: TimeInterval, duration: TimeInterval)] {
        let history = appModel.history.entries
        let byID = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
        // 只保留"磁盘上仍然存在"的文件
        return appModel.localFiles
            .compactMap { file -> (WatchMediaFile, TimeInterval, TimeInterval)? in
                guard let entry = byID[file.id] else { return nil }
                return (file, entry.position, entry.duration)
            }
            .sorted { lhs, rhs in
                let a = byID[lhs.0.id]?.lastPlayedAt ?? .distantPast
                let b = byID[rhs.0.id]?.lastPlayedAt ?? .distantPast
                return a > b
            }
    }

    var body: some View {
        // —— 必须用 List：.swipeActions 只在 List 行上生效（ScrollView/VStack 里会被忽略）。
        //    行默认背景/分隔线/内边距抹掉，保留自定义极简样式。
        List {
            brandRow
                .plainListRow()

            if let hero = heroItem {
                heroCard(item: hero)
                    .padding(.top, 10)
                    .plainListRow()

                sectionHeader(L("最近播放"))
                    .padding(.top, 14)
                    .plainListRow()

                ForEach(Array(recentItems.dropFirst().enumerated()), id: \.element.file.id) { _, item in
                    minimalRow(file: item.file, position: item.position, duration: item.duration)
                        .plainListRow()
                }
            } else {
                emptyState
                    .plainListRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(WatchTheme.background.ignoresSafeArea())
        .alert(item: $showInfo) { f in
            Alert(
                title: Text(f.fileName),
                message: Text(alertDetail(for: f)),
                dismissButton: .default(Text(L("知道了")))
            )
        }
    }

    // MARK: - 品牌行（汽水音乐左上角 wordmark 风）

    private var brandRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "play.fill")
                .font(.system(size: 10, weight: .black))
                .foregroundStyle(.black)
                .frame(width: 18, height: 18)
                .background(WatchTheme.accent)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text("VistaPlayer")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textPrimary)
            Spacer()
            Button {
                appModel.refreshLocalFiles()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WatchTheme.textTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 8)
    }

    // MARK: - 继续播放 Hero 卡

    /// Hero 卡数据：正在播放的文件优先，否则取最近一条
    private var heroItem: (file: WatchMediaFile, position: TimeInterval, duration: TimeInterval)? {
        if let liveID = liveFileID,
           let item = recentItems.first(where: { $0.file.id == liveID }) {
            return item
        }
        return recentItems.first
    }

    private func heroCard(item: (file: WatchMediaFile, position: TimeInterval, duration: TimeInterval)) -> some View {
        let file = item.file
        let live = file.id == liveFileID
        // 正在播放 → 进度/时间取播放器实时值；否则取历史快照
        let pos = live ? player.position : item.position
        let dur = live ? player.duration : item.duration
        let progress: Double = dur > 0 ? min(max(pos / dur, 0), 1) : 0
        let caption: String = {
            guard live else { return L("继续播放") }
            switch player.state {
            case .playing: return L("正在播放")
            case .paused:  return L("已暂停")
            default:       return L("加载中…")
            }
        }()

        return Button(action: { /* no-op；命中测试用 onTapGesture */ }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    coverArt(for: file, size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 3) {
                            if live && player.state == .playing {
                                Image(systemName: "waveform")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(WatchTheme.accent)
                                    .symbolEffect(.variableColor.iterative, options: .repeating)
                            }
                            Text(caption)
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(WatchTheme.accent)
                        }
                        Text(file.fileNameStem)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(WatchTheme.textPrimary)
                            .lineLimit(1)
                        Text("\(formatHMS(pos)) / \(formatHMS(dur)) · \(file.fileExtension.uppercased())")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(WatchTheme.textTertiary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                // 细进度条（汽水底部播放条风）
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                        Capsule()
                            .fill(WatchTheme.accent)
                            .frame(width: proxy.size.width * progress)
                    }
                }
                .frame(height: 3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(WatchTheme.cardSoft)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                let isBad = appModel.integrity(of: file)?.status == .corrupted
                if isBad { showInfo = file } else { appModel.play(file) }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 分区标题

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(WatchTheme.textSecondary)
            .padding(.horizontal, 2)
    }

    // MARK: - 极简列表行（无卡片底，行间细分隔线）

    private func minimalRow(file: WatchMediaFile, position: TimeInterval, duration: TimeInterval) -> some View {
        let isCurrent = playlist.current?.id == file.id
        let isBad = appModel.integrity(of: file)?.status == .corrupted
        // 正在播放 → 行内时间/进度实时刷新
        let live = file.id == liveFileID
        let pos = live ? player.position : position
        let dur = live ? player.duration : duration

        return Button(action: { /* no-op */ }) {
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    coverArt(for: file, size: 32)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.fileNameStem)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(isBad ? Color.red : WatchTheme.textPrimary)
                            .lineLimit(1)
                        Text("\(formatHMS(pos)) / \(formatHMS(dur))")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(live ? WatchTheme.accent : WatchTheme.textTertiary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)

                    if live {
                        // 实时状态指示：播放中=波形动画，暂停=暂停符
                        Image(systemName: player.state == .playing ? "waveform" : "pause.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(WatchTheme.accent)
                            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: player.state == .playing)
                    } else if isCurrent {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(WatchTheme.textTertiary)
                    }
                }
                .padding(.vertical, 7)

                // 细分隔线（缩进到封面右侧对齐）
                Rectangle()
                    .fill(WatchTheme.hairline)
                    .frame(height: 0.5)
                    .padding(.leading, 41)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isBad { showInfo = file } else { appModel.play(file) }
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                appModel.delete(file)
            } label: { Label(L("删除"), systemImage: "trash") }
        }
    }

    // MARK: - 封面（暖橙渐变 + 类型符号，替代真实专辑图）

    private func coverArt(for file: WatchMediaFile, size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.30, green: 0.19, blue: 0.10),
                            Color(red: 0.13, green: 0.09, blue: 0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: file.symbolName)
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(WatchTheme.accent)
        }
        .frame(width: size, height: size)
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "play.rectangle.on.rectangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(WatchTheme.textTertiary)
            Text(L("暂无播放记录"))
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textSecondary)
            Text(L("从「媒体库」打开一个文件，\n这里会显示你的断点与进度"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(WatchTheme.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    // MARK: - 详情

    private func alertDetail(for file: WatchMediaFile) -> String {
        let report = appModel.integrity(of: file)
        let entry = appModel.history.entry(for: file)
        var parts: [String] = []
        parts.append(String(format: L("大小：%@"), file.formattedSize))
        parts.append(String(format: L("类型：%@"), file.mediaType.rawValue.uppercased()))
        if let e = entry {
            parts.append(String(format: L("上次播放：%@ / %@"), formatHMS(e.position), formatHMS(e.duration)))
        }
        if let r = report {
            parts.append(String(format: L("完整性：%@%@"), r.shortLabel, r.reason.map { String(format: L("（%@）"), $0) } ?? ""))
        }
        return parts.joined(separator: "\n")
    }

    // MARK: - Format

    private func formatHMS(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        let m = (s % 3600) / 60
        let sec = s % 60
        return String(format: "%d:%02d", m, sec)
    }
}

private extension WatchMediaFile {
    /// "曲名（去扩展名）"，首页标题用
    var fileNameStem: String {
        (fileName as NSString).deletingPathExtension
    }
    var fileExtension: String { (filePath as NSString).pathExtension }
}

private extension View {
    /// 清除 List 行的默认背景/内边距（保留自定义极简样式；
    /// watchOS 没有 listRowSeparator，plain List 默认不画分隔线）
    func plainListRow() -> some View {
        self
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
    }
}
