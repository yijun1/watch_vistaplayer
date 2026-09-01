//
//  WatchLibraryView.swift
//  VistaPlayer Watch App
//
//  媒体库视图 —— 借鉴汽水音乐的极简深色风（与 WatchHomeView 同一语言）：
//    - 顶部：标题 + 排序入口；「全部」页带 全部/音频/视频 胶囊过滤
//    - 列表：极简行（封面符号 + 标题 + 副信息），无重卡片边框，行间细分隔线
//    - 点击：正常 → playlist.beginPlayback + appModel.play 切入播放器
//            损坏 → 弹窗详情
//    - 扫动：删除 / 重命名 / 信息
//    - 自动：appModel.$localFiles 变化时，playlist orderedFiles 跟随刷新
//

import SwiftUI

/// 库视图（按 playlist.filter 固定为 audio/video/all 过滤）
struct WatchLibraryView: View {
    @EnvironmentObject var appModel: WatchAppModel
    @EnvironmentObject var playlist: WatchPlaylistStore

    /// 预设过滤：由外部调用者（RootView）注入，例如音频库/视频库/全部库
    let preferredFilter: WatchPlaylistStore.Filter

    // 交互状态
    // ⚠️ 弹窗统一走单一 .alert(item:)：SwiftUI 在同一视图上叠多个 .alert
    // （isPresented + item）时后者会吞掉前者 —— 这正是「点删除没反应」的根因
    @State private var activeAlert: LibraryAlert?
    @State private var fileToRename: WatchMediaFile?
    @State private var renameText = ""
    @State private var showingSortSheet = false

    /// 本视图所有 alert 的统一入口（删除确认 / 文件详情）
    private enum LibraryAlert: Identifiable {
        case deleteConfirm(WatchMediaFile)
        case detail(WatchMediaFile)
        var id: String {
            switch self {
            case .deleteConfirm(let f): return "del-" + f.id
            case .detail(let f): return "info-" + f.id
            }
        }
    }

    /// 对应当前过滤的显示数据（= playlist.orderedFiles 因为 playlist.filter 我们在这里控制）
    private var rows: [WatchMediaFile] { playlist.orderedFiles }

    /// 当前行是否就是正在播放的 → 高亮
    private func isCurrent(_ file: WatchMediaFile) -> Bool {
        playlist.current?.id == file.id
    }

    /// 进入页面时：把 playlist.filter 对齐到本视图预设；退出时不用还原（下一个视图会重新对齐）。
    @MainActor
    private func applyPreferredFilter() {
        if playlist.filter != preferredFilter {
            playlist.filter = preferredFilter
        }
    }

    var body: some View {
        // —— 必须用 List 而不是 ScrollView：.swipeActions 只在 List 行上生效，
        //    套在 ScrollView/VStack 里会被静默忽略（左滑不显示删除按钮的根因）。
        //    行默认背景/分隔线/内边距全部抹掉，保留自定义极简样式。
        List {
            header
                .plainListRow()

            if rows.isEmpty {
                emptyState
                    .plainListRow()
            } else {
                ForEach(rows, id: \.id) { file in
                    row(for: file)
                        .plainListRow()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(WatchTheme.background.ignoresSafeArea())
        .onAppear { applyPreferredFilter() }
        .onChange(of: preferredFilter) { _, _ in applyPreferredFilter() }
        .searchable(text: $playlist.searchText, placement: .automatic, prompt: L("搜索文件名"))
        .alert(item: $activeAlert, content: alertContent)
        .sheet(item: $fileToRename) { f in renameSheet(for: f) }
        .confirmationDialog(L("排序方式"), isPresented: $showingSortSheet, titleVisibility: .visible) {
            ForEach(WatchPlaylistSortOrder.allCases) { o in
                Button("\(o.title)\(playlist.sortOrder == o ? L("（当前）") : "")") {
                    playlist.sortOrder = o
                }
            }
            Button(L("取消"), role: .cancel) {}
        }
    }

    // MARK: - 顶部 Header（标题 + 过滤胶囊 + 排序）

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(preferredFilter == .all ? L("媒体库") : preferredFilter.title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(WatchTheme.textPrimary)
                Spacer()
                // 排序入口（弱化小字按钮）
                Button {
                    showingSortSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 9, weight: .semibold))
                        Text(playlist.sortOrder.title)
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                    }
                    .foregroundStyle(WatchTheme.textTertiary)
                }
                .buttonStyle(.plain)
            }

            // 类型过滤胶囊（全部/音频/视频）—— 仅「全部库」页显示
            if preferredFilter == .all {
                filterSegment
            }

            // 数量一行带过（替代旧的重徽标统计）
            Text(String(format: L("%lld 个文件"), rows.count))
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(WatchTheme.textTertiary)
                .padding(.horizontal, 2)
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var filterSegment: some View {
        HStack(spacing: 6) {
            ForEach(WatchPlaylistStore.Filter.allCases) { f in
                Button(action: { /* no-op, onTapGesture 负责 */ }) {
                    Text(f.title)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(playlist.filter == f ? WatchTheme.accent.opacity(0.22) : WatchTheme.cardSoft)
                        )
                        .foregroundStyle(playlist.filter == f ? WatchTheme.accent : WatchTheme.textTertiary)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            playlist.filter = f
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: preferredFilter.symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(WatchTheme.textTertiary)
            Text(String(format: L("这里还没有%@文件"), preferredFilter.title))
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textSecondary)
            Text(L("在「下载」页从 Mac 服务器下载，\n完成后会自动出现在这里"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(WatchTheme.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 44)
    }

    // MARK: - 极简列表行

    @ViewBuilder
    private func row(for file: WatchMediaFile) -> some View {
        let integrity = appModel.integrity(of: file)
        let isBad = integrity?.status == .corrupted
        let current = isCurrent(file)

        Button(action: { /* no-op；命中测试交给 onTapGesture（List+Button.plain watchOS 吞手势）*/ }) {
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    // 封面符号（暖橙渐变小块）
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(isBad ? Color.red : WatchTheme.accent)
                    }
                    .frame(width: 32, height: 32)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.fileNameStem)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(isBad ? Color.red : (current ? WatchTheme.accent : WatchTheme.textPrimary))
                            .lineLimit(1)
                        HStack(spacing: 3) {
                            Text("\(file.fileExtension.uppercased()) · \(file.formattedSize)")
                            if let entry = appModel.history.entry(for: file), entry.duration > 0 {
                                Text("· \(Int((entry.position / entry.duration) * 100))%")
                                    .foregroundStyle(WatchTheme.accent)
                            }
                        }
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(WatchTheme.textTertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)

                    if current {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(WatchTheme.accent)
                    }
                }
                .padding(.vertical, 7)

                Rectangle()
                    .fill(WatchTheme.hairline)
                    .frame(height: 0.5)
                    .padding(.leading, 41)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isBad {
                    activeAlert = .detail(file)
                } else {
                    appModel.play(file)
                }
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                activeAlert = .deleteConfirm(file)
            } label: { Label(L("删除"), systemImage: "trash") }
            Button {
                fileToRename = file
            } label: { Label(L("重命名"), systemImage: "pencil") }
                .tint(.orange)
            Button {
                activeAlert = .detail(file)
            } label: { Label(L("信息"), systemImage: "info.circle") }
                .tint(.blue)
        }
    }

    // MARK: - 重命名面板（watchOS TextField 点击后走系统 听写/随手写 输入）

    @ViewBuilder
    private func renameSheet(for file: WatchMediaFile) -> some View {
        let ext = (file.filePath as NSString).pathExtension
        VStack(spacing: 10) {
            Text(L("重命名"))
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textPrimary)

            TextField(L("文件名"), text: $renameText)

            if !ext.isEmpty {
                Text(String(format: L("扩展名 .%@ 保持不变"), ext))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(WatchTheme.textTertiary)
            }

            Button(L("保存")) {
                appModel.rename(file, toNewStem: renameText)
                fileToRename = nil
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .tint(WatchTheme.accent)

            Button(L("取消"), role: .cancel) {
                fileToRename = nil
            }
        }
        .padding(.horizontal, 8)
        .background(WatchTheme.background.ignoresSafeArea())
        .onAppear {
            renameText = (file.fileName as NSString).deletingPathExtension
        }
    }

    // MARK: - Actions

    /// 统一 alert 出口（删除确认 / 文件详情）
    private func alertContent(for item: LibraryAlert) -> Alert {
        switch item {
        case .deleteConfirm(let f):
            return Alert(
                title: Text(L("删除文件")),
                message: Text(String(format: L("确定要永久删除「%@」吗？"), f.fileName)),
                primaryButton: .destructive(Text(L("删除"))) {
                    appModel.delete(f)
                },
                secondaryButton: .cancel()
            )
        case .detail(let f):
            return detailAlert(for: f)
        }
    }

    private func detailAlert(for f: WatchMediaFile) -> Alert {
        let report = appModel.integrity(of: f)
        let entry = appModel.history.entry(for: f)
        var msg: [String] = []
        msg.append(String(format: L("路径：%@"), (f.filePath as NSString).lastPathComponent))
        msg.append(String(format: L("大小：%@"), f.formattedSize))
        msg.append(String(format: L("类型：%@"), f.mediaType.rawValue.uppercased()))
        if let e = entry {
            msg.append(String(format: L("断点：%@ / %@"), hm(e.position), hm(e.duration)))
        }
        if let r = report {
            msg.append(String(format: L("完整性：%@%@"), r.shortLabel, r.reason.map { String(format: L("（%@）"), $0) } ?? ""))
        }
        let isBad = report?.status == .corrupted
        if isBad {
            return Alert(
                title: Text(f.fileName),
                message: Text(msg.joined(separator: "\n")),
                primaryButton: .destructive(Text(L("删除文件")), action: {
                    appModel.delete(f)
                }),
                secondaryButton: .cancel(Text(L("关闭")))
            )
        } else {
            return Alert(
                title: Text(f.fileName),
                message: Text(msg.joined(separator: "\n")),
                primaryButton: .default(Text(L("立即播放")), action: {
                    appModel.play(f)
                }),
                secondaryButton: .cancel(Text(L("关闭")))
            )
        }
    }

    private func hm(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        let m = (s % 3600) / 60
        let sec = s % 60
        return String(format: "%d:%02d", m, sec)
    }
}

private extension WatchMediaFile {
    var fileNameStem: String { (fileName as NSString).deletingPathExtension }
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
