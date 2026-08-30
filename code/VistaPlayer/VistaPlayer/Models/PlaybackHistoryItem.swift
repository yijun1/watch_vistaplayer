import Foundation
import SwiftData

/// 断点续播记录（§7 数据层）：播放位置 + 上次音轨/字幕轨 + 安全域书签。
@Model
final class PlaybackHistoryItem {
    /// 文件路径（唯一键）。
    @Attribute(.unique) var filePath: String
    var fileName: String
    /// security-scoped bookmark（文件 App 外部位置重开时用）。
    var bookmark: Data?
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var lastPlayedAt: Date = Date()
    var audioID: Int?
    var subtitleID: Int?

    init(filePath: String, fileName: String, bookmark: Data? = nil) {
        self.filePath = filePath
        self.fileName = fileName
        self.bookmark = bookmark
    }

    /// 观看进度 0...1（无时长信息时为 0）。
    var progress: Double {
        duration > 0 ? min(max(position / duration, 0), 1) : 0
    }
}

/// 历史记录的读写封装（§7）。全部主线程访问。
@MainActor
final class HistoryStore {

    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func item(for filePath: String) -> PlaybackHistoryItem? {
        let predicate = #Predicate<PlaybackHistoryItem> { $0.filePath == filePath }
        var descriptor = FetchDescriptor(predicate: predicate)
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// 记录唯一键：本地文件用路径；网络流的路径分量会丢主机信息，用完整 URL。
    /// 剔除 user:password（WebDAV 直链内嵌凭证，§5），避免明文密码落盘。
    static func key(for url: URL) -> String {
        guard !url.isFileURL,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user != nil || components.password != nil else {
            return url.isFileURL ? url.path : url.absoluteString
        }
        components.user = nil
        components.password = nil
        return components.url?.absoluteString ?? url.absoluteString
    }

    /// 打开文件时登记（不存在则插入），并持久化书签。
    @discardableResult
    func record(url: URL, bookmark: Data?) -> PlaybackHistoryItem {
        let key = HistoryStore.key(for: url)
        if let existing = item(for: key) {
            existing.lastPlayedAt = Date()
            if let bookmark { existing.bookmark = bookmark }
            try? context.save()
            return existing
        }
        let item = PlaybackHistoryItem(
            filePath: key,
            fileName: url.lastPathComponent,
            bookmark: bookmark
        )
        context.insert(item)
        try? context.save()
        return item
    }

    /// 周期性与关闭时保存进度。
    func updateProgress(url: URL, position: TimeInterval, duration: TimeInterval) {
        guard let item = item(for: HistoryStore.key(for: url)) else { return }
        item.position = position
        item.duration = duration
        try? context.save()
    }

    /// 从头播放/播完时清除断点，避免下次误恢复。
    func clearProgress(url: URL) {
        guard let item = item(for: HistoryStore.key(for: url)) else { return }
        item.position = 0
        try? context.save()
    }

    func delete(_ item: PlaybackHistoryItem) {
        context.delete(item)
        try? context.save()
    }

    /// 清空全部播放记录（首页"清除全部"）。
    func deleteAll() {
        try? context.delete(model: PlaybackHistoryItem.self)
        try? context.save()
    }
}
