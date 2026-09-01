//
//  WatchPlaylistStore.swift
//  VistaPlayer Watch App
//
//  播放队列管理（对应 iOS 端 LocalFolderBrowserView.open(urls:startIndex:) 的语义）：
//  - 维护全局播放队列（默认 = 当前库视图的所有本地文件，按名称排序）
//  - currentIndex 指当前正在播放的文件（nil = 未选择）
//  - 联动 settings.shuffleEnabled / settings.loopMode 自动决定 next()
//  - 当 appModel.localFiles 变化 → refreshQueueIfNeeded() 同步重建（已下载文件
//    自动进入队列，保证播放列表即时更新）
//

import Foundation
import Combine
import SwiftUI

/// 排序键
enum WatchPlaylistSortOrder: String, CaseIterable, Identifiable {
    case name, date, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return L("名称")
        case .date: return L("日期")
        case .size: return L("大小")
        }
    }
}

@MainActor
final class WatchPlaylistStore: ObservableObject {

    // MARK: - 依赖

    private weak var appModel: WatchAppModel?
    private var settingsCancellable: AnyCancellable?
    private var filesCancellable: AnyCancellable?

    // MARK: - 状态

    /// 队列里全部文件（按当前 sortOrder 排好序）
    @Published private(set) var orderedFiles: [WatchMediaFile] = []

    /// 当前指向的索引（nil = 未选中）
    @Published private(set) var currentIndex: Int?

    /// 当前文件（便利计算属性）
    var current: WatchMediaFile? {
        guard let i = currentIndex, orderedFiles.indices.contains(i) else { return nil }
        return orderedFiles[i]
    }

    /// 队列过滤：只看音频 / 视频 / 全部
    enum Filter: String, CaseIterable, Identifiable {
        case all, audio, video
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all:   return L("全部")
            case .audio: return L("音频")
            case .video: return L("视频")
            }
        }
        var symbol: String {
            switch self {
            case .all:   return "square.stack.3d.up"
            case .audio: return "music.note"
            case .video: return "film"
            }
        }
    }

    /// 当前过滤器（UI 驱动）
    @Published var filter: Filter = .all {
        didSet { rebuildOrderedFiles() }
    }

    /// 当前搜索关键字（UI 驱动，忽略大小写）
    @Published var searchText: String = "" {
        didSet { rebuildOrderedFiles() }
    }

    /// 当前排序（UI 驱动）
    @Published var sortOrder: WatchPlaylistSortOrder = .date {
        didSet { rebuildOrderedFiles() }
    }

    // MARK: - 生命周期

    func attach(appModel: WatchAppModel) {
        self.appModel = appModel
        // 监听 localFiles 变化（刷新本地文件/下载完成 → 队列自动重建）
        filesCancellable = appModel.$localFiles
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.rebuildOrderedFiles(preserveCurrent: true) }
            }
        // 设置页 shuffle/loop 变化直接打印（切歌逻辑会在 next() 内部读取 settings 最新值，
        // 保证 UI toggle 后立即生效，不需要额外缓存）
        settingsCancellable = appModel.settings.$shuffleEnabled
            .merge(with: appModel.settings.$loopMode.map { _ in false })
            .receive(on: DispatchQueue.main)
            .sink { _ in } // 只用作将来扩展，真正逻辑用动态读取
    }

    // MARK: - 构建队列

    /// 按 filter/searchText/sortOrder 生成有序队列。
    private func rebuildOrderedFiles(preserveCurrent: Bool = false) {
        guard let app = appModel else { return }
        let all = app.localFiles

        // 1. filter
        var filtered = all
        switch filter {
        case .audio: filtered = all.filter { $0.mediaType == .audio }
        case .video: filtered = all.filter { $0.mediaType == .video }
        case .all:   break
        }

        // 2. search
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            filtered = filtered.filter {
                $0.fileName.localizedCaseInsensitiveContains(needle)
            }
        }

        // 3. sort
        switch sortOrder {
        case .name:
            filtered.sort { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        case .date:
            filtered.sort { $0.modifiedAt > $1.modifiedAt }
        case .size:
            filtered.sort { $0.fileSize > $1.fileSize }
        }

        let oldCurrentID = current?.id
        orderedFiles = filtered

        // 4. 如旧 current 还在新队列里，保留指向；否则置 nil
        if preserveCurrent, let oldID = oldCurrentID,
           let newIdx = orderedFiles.firstIndex(where: { $0.id == oldID }) {
            currentIndex = newIdx
        } else if orderedFiles.isEmpty {
            currentIndex = nil
        } else if let idx = currentIndex, !orderedFiles.indices.contains(idx) {
            // 旧索引越界（例如文件被删）→ 切到最接近的有效位置
            currentIndex = min(idx, orderedFiles.count - 1)
        }
        print("📚 [Playlist] rebuild: filter=\(filter.rawValue), sort=\(sortOrder.rawValue), count=\(orderedFiles.count), currentIndex=\(currentIndex ?? -1)")
    }

    // MARK: - 播放入口（最常用：从"用户点某一行"进入 → 全量重建队列并定位）

    /// 以当前过滤/搜索后的文件作为播放队列，从 `file` 开始播放（iOS
    /// LocalFolderBrowserView.open(urls:startIndex:) 的 watch 语义版本）。
    /// 返回 true = 成功切到播放队列并选中；false = 损坏/不存在。
    @discardableResult
    func beginPlayback(from file: WatchMediaFile, filter: Filter = .all) -> Bool {
        self.filter = filter
        rebuildOrderedFiles(preserveCurrent: false)
        // 重新定位：如果目标 file 不是当前 filter 里的（例如 filter=音频 但 file 是视频），
        // 就切回 .all 再找一次。
        if let idx = orderedFiles.firstIndex(where: { $0.id == file.id }) {
            currentIndex = idx
        } else {
            self.filter = .all
            rebuildOrderedFiles(preserveCurrent: false)
            if let idx = orderedFiles.firstIndex(where: { $0.id == file.id }) {
                currentIndex = idx
            } else {
                currentIndex = nil
                return false
            }
        }
        print("📚 [Playlist] beginPlayback: startIndex=\(currentIndex ?? -1), file=\(file.fileName), queueCount=\(orderedFiles.count)")
        return true
    }

    // MARK: - 上下首切换（联动 shuffle + loop）

    /// 切到下一首。播完回调、⏭ 按钮、NowPlaying nextTrack 回调统一用此函数。
    /// 根据 settings.loopMode / shuffleEnabled 行为：
    ///   loop.one → 重播当前 current（直接 return current，由外层 seek(to:0)+play）
    ///   shuffle.on → 在所有文件里随机选另一个（避免选回自己，队列 len<=1 除外）
    ///   loop.all → next 越过尾部后，回到第 0 条
    ///   loop.off → 越过尾部停在尾部并 return nil
    @discardableResult
    func advanceToNext(reason: String = "next") -> WatchMediaFile? {
        guard !orderedFiles.isEmpty else { return nil }
        guard let settings = appModel?.settings else { return current }

        // (1) 单曲循环：不切索引，返回当前文件（调用方应 seek:0 并 play）
        if settings.loopMode == .one {
            print("📚 [Playlist] advanceToNext(\(reason)): loop=one → stay same file")
            return current
        }

        // (2) 随机 → 在未选过的下标里随机
        if settings.shuffleEnabled && orderedFiles.count > 1 {
            let cur = currentIndex ?? 0
            var candidates = Array(orderedFiles.indices).filter { $0 != cur }
            if candidates.isEmpty { return current }
            candidates.shuffle()
            currentIndex = candidates[0]
            if let f = current {
                print("📚 [Playlist] advanceToNext(\(reason)): shuffle → idx=\(currentIndex ?? -1), \(f.fileName)")
            }
            return current
        }

        // (3) 顺序 next
        let nextIdx: Int?
        switch (currentIndex, settings.loopMode) {
        case (.none, _):
            nextIdx = 0
        case (.some(let cur), .off):
            nextIdx = (cur + 1 < orderedFiles.count) ? cur + 1 : nil
        case (.some(let cur), .all):
            nextIdx = (cur + 1) % orderedFiles.count
        case (.some(let cur), .one):
            // 理论不会走到（上面已经处理 one），但仍安全。
            nextIdx = cur
        }

        // loop.off 越过尾部：nextIdx=nil → 保持 currentIndex 在原位（停在最后一首），
        // 返回 nil 让调用方停止。不要写成 currentIndex = nil —— 那会把队列索引清空，
        // 下一次 advance 会从 (.none) 分支绕回第 0 首，违背 loop.off 「播完即停」语义。
        guard let nextIdx else {
            print("📚 [Playlist] advanceToNext(\(reason)): loop=off → stop at end")
            return nil
        }
        currentIndex = nextIdx
        if let f = current {
            print("📚 [Playlist] advanceToNext(\(reason)): idx=\(nextIdx), \(f.fileName)")
        }
        return current
    }

    /// 切到上一首（⏮ 按钮 / NowPlaying prevTrack）。单曲循环 / 随机 的对称处理：
    /// loop.one → 重播当前；shuffle → 随机另一个；loop.all 越过 0 回到队尾。
    @discardableResult
    func retreatToPrev() -> WatchMediaFile? {
        guard !orderedFiles.isEmpty else { return nil }
        guard let settings = appModel?.settings else { return current }

        if settings.loopMode == .one {
            return current
        }
        if settings.shuffleEnabled && orderedFiles.count > 1 {
            let cur = currentIndex ?? 0
            var candidates = Array(orderedFiles.indices).filter { $0 != cur }
            if candidates.isEmpty { return current }
            candidates.shuffle()
            currentIndex = candidates[0]
            if let f = current {
                print("📚 [Playlist] retreatToPrev: shuffle → idx=\(currentIndex ?? -1), \(f.fileName)")
            }
            return current
        }

        let prevIdx: Int
        switch (currentIndex, settings.loopMode) {
        case (.none, _):
            prevIdx = orderedFiles.count - 1
        case (.some(let cur), .off):
            prevIdx = max(cur - 1, 0)
        case (.some(let cur), .all):
            prevIdx = (cur - 1 + orderedFiles.count) % orderedFiles.count
        case (.some(let cur), .one):
            prevIdx = cur
        }
        currentIndex = prevIdx
        if let f = current {
            print("📚 [Playlist] retreatToPrev: idx=\(prevIdx), \(f.fileName)")
        }
        return current
    }

    /// 强制把 index 切到指定 id（WatchPlayerView onAppear 时把 playlist currentIndex 对齐
    /// appModel.selectedPlayFile，保证 ⏮⏭ 从正确位置开始）。
    func sync(to file: WatchMediaFile, filter: Filter = .all) {
        self.filter = filter
        rebuildOrderedFiles(preserveCurrent: false)
        if let idx = orderedFiles.firstIndex(where: { $0.id == file.id }) {
            currentIndex = idx
        } else {
            self.filter = .all
            rebuildOrderedFiles(preserveCurrent: false)
            currentIndex = orderedFiles.firstIndex(where: { $0.id == file.id })
        }
    }
}
