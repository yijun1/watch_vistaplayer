//
//  WatchHistoryStore.swift
//  VistaPlayer Watch App
//
//  播放历史 —— JSON 文件持久化
//

import Foundation
import Combine

/// 单条历史记录
struct WatchHistoryEntry: Codable, Identifiable, Hashable {
    let id: String
    let fileName: String
    let filePath: String
    var position: TimeInterval
    var duration: TimeInterval
    var lastPlayedAt: Date
}

/// 历史记录存储管理
final class WatchHistoryStore: ObservableObject {
    
    @Published private(set) var entries: [WatchHistoryEntry] = []
    
    private let fileURL: URL
    private let maxEntries = 100
    
    init() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.fileURL = docs.appendingPathComponent("History.json")
        load()
    }
    
    // MARK: - CRUD
    
    func upsert(_ entry: WatchHistoryEntry) {
        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[idx] = entry
        } else {
            entries.insert(entry, at: 0)
        }
        // 限制数量
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        save()
    }
    
    /// 记录一次播放：条目存在则更新进度，不存在则插入（upsert 语义）。
    /// ⚠️ 播放进度回写必须走这里 —— 只用 updatePosition 的话新条目永远不会被创建。
    func record(file: WatchMediaFile, position: TimeInterval, duration: TimeInterval) {
        upsert(WatchHistoryEntry(
            id: file.id,
            fileName: file.fileName,
            filePath: file.filePath,
            position: position,
            duration: duration,
            lastPlayedAt: Date()
        ))
    }

    func updatePosition(id: String, position: TimeInterval, duration: TimeInterval) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].position = position
            entries[idx].duration = duration
            entries[idx].lastPlayedAt = Date()
            save()
        }
    }
    
    func remove(id: String) {
        entries.removeAll { $0.id == id }
        save()
    }
    
    func entry(for file: WatchMediaFile) -> WatchHistoryEntry? {
        entries.first { $0.id == file.id }
    }
    
    // MARK: - Persistence
    
    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([WatchHistoryEntry].self, from: data) else {
            return
        }
        entries = decoded.sorted { $0.lastPlayedAt > $1.lastPlayedAt }
    }
    
    private func save() {
        do {
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[WatchHistoryStore] save error: \(error)")
        }
    }
}
