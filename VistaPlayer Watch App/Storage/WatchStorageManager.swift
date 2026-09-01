//
//  WatchStorageManager.swift
//  VistaPlayer Watch App
//
//  文件存储管理：存储配额 + LRU 清理
//

import Foundation

final class WatchStorageManager {
    
    private let fm = FileManager.default
    
    /// Documents/Played/ —— 用户下载的已确认文件
    private var playedDir: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Played", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
    
    /// Documents/Tmp/ —— 下载中临时文件
    private var tmpDir: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Tmp", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
    
    /// Documents/Downloads/ —— 下载完成待确认（根目录；按 mediaType 自动归档到子目录）
    private var downloadsDir: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // 首次启动时确保子目录存在，防止分类归档失败
        for sub in ["Audio", "Video", "Other"] {
            let d = dir.appendingPathComponent(sub, isDirectory: true)
            if !fm.fileExists(atPath: d.path) {
                try? fm.createDirectory(at: d, withIntermediateDirectories: true)
            }
        }
        return dir
    }

    /// Documents/Downloads/Audio（按扩展名分类的音频目录）
    var downloadsAudioDir: URL {
        let d = downloadsDir.appendingPathComponent("Audio", isDirectory: true)
        if !fm.fileExists(atPath: d.path) {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        return d
    }

    /// Documents/Downloads/Video（按扩展名分类的视频目录）
    var downloadsVideoDir: URL {
        let d = downloadsDir.appendingPathComponent("Video", isDirectory: true)
        if !fm.fileExists(atPath: d.path) {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        return d
    }

    /// Documents/Downloads/Other（扩展名未知的下载文件）
    var downloadsOtherDir: URL {
        let d = downloadsDir.appendingPathComponent("Other", isDirectory: true)
        if !fm.fileExists(atPath: d.path) {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        return d
    }

    /// 根据扩展名返回下载分类目录（供下载完成后自动归档）。
    func downloadsCategoryDir(for ext: String) -> URL {
        let low = ext.lowercased()
        switch low {
        case "mp4", "m4v", "mov", "3gp", "m4b",
             "mkv", "avi", "wmv", "flv", "webm", "ts", "m2ts",
             "mpg", "mpeg", "rmvb", "rm", "vob", "asf":
            return downloadsVideoDir
        case "mp3", "m4a", "aac", "wav",
             "flac", "ogg", "opus", "wma", "ape", "mka":
            return downloadsAudioDir
        default:
            return downloadsOtherDir
        }
    }

    /// 将一个刚刚保存到目录的文件按扩展名分类归档（跨目录移动 + manifest 同步迁移）。
    /// 返回移动后的新 URL（若无需移动/移动失败，返回原值）。
    @discardableResult
    func organizeDownloadedFile(original url: URL) -> URL {
        let srcDir = url.deletingLastPathComponent()
        // 已经在分类子目录里（或 Played/Tmp）→ 不做重复移动
        let className = String(srcDir.lastPathComponent)
        if ["Audio", "Video", "Other", "Played", "Tmp"].contains(className) {
            return url
        }
        let ext = url.pathExtension
        let dstDir = downloadsCategoryDir(for: ext)
        // 已经在 dstDir 里（根目录=Downloads 直接就等于 dstDir 不可能，但做一层保护）
        guard srcDir.standardizedFileURL != dstDir.standardizedFileURL else { return url }
        let oldName = url.lastPathComponent
        var dest = dstDir.appendingPathComponent(oldName)
        // 重名 → 加序号
        if fm.fileExists(atPath: dest.path) {
            let name = (oldName as NSString).deletingPathExtension
            let e = (oldName as NSString).pathExtension
            var i = 1
            while fm.fileExists(atPath: dest.path) {
                let newName = e.isEmpty ? "\(name) (\(i))" : "\(name) (\(i)).\(e)"
                dest = dstDir.appendingPathComponent(newName)
                i += 1
            }
        }
        guard fm.fileExists(atPath: url.path) else { return url }
        do {
            try fm.moveItem(at: url, to: dest)
            print("🗂 [Storage] 分类归档: \(oldName) → \(dstDir.lastPathComponent)/\(dest.lastPathComponent)")
            // manifest 跨目录迁移：srcDir → dstDir（必要时按新文件名重写 entry）
            let integrity = WatchIntegrityChecker(storage: self)
            var srcDict = integrity.loadManifest(for: srcDir)
            if var entry = srcDict.removeValue(forKey: oldName) {
                entry = DownloadManifestEntry(
                    fileName: dest.lastPathComponent,
                    expectedBytes: entry.expectedBytes,
                    actualBytes: entry.actualBytes,
                    sourceURL: entry.sourceURL,
                    downloadedAt: entry.downloadedAt,
                    etag: entry.etag,
                    quickFingerprint: entry.quickFingerprint
                )
                var dstDict = integrity.loadManifest(for: dstDir)
                dstDict[entry.fileName] = entry
                integrity.saveManifest(Array(srcDict.values), for: srcDir)
                integrity.saveManifest(Array(dstDict.values), for: dstDir)
            }
            return dest
        } catch {
            print("🗂 [Storage] 分类归档失败: \(oldName), error=\(error)")
            return url
        }
    }

    // MARK: - 列出文件

    func listFiles() -> [WatchMediaFile] {
        var files: [WatchMediaFile] = []
        // 扫描目录：Played(已看过) + Downloads(根下残留) + Downloads/Audio/Video/Other(分类)
        // 用递归一层：如果目录包含子目录（Audio/Video/Other），同时读取子目录内容避免漏掉分类归档后的文件。
        var dirs: [URL] = [playedDir, downloadsDir]
        dirs.append(contentsOf: [downloadsAudioDir, downloadsVideoDir, downloadsOtherDir])
        for dir in dirs {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            ) else { continue }
            for url in urls {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory ?? false { continue } // 分类目录本身不是文件
                guard let mediaFile = WatchMediaFile.fromFile(fileURL: url) else { continue }
                // 过滤 .unknown 附属文件（如随音频下载的 .lrc 歌词）：
                // 它们不可播放，混进媒体库/播放列表会导致点击播放失败、连播时触发秒切熔断
                if mediaFile.mediaType == .unknown { continue }
                files.append(mediaFile)
            }
        }
        // 按修改时间倒序
        return files.sorted { $0.modifiedAt > $1.modifiedAt }
    }
    
    // MARK: - 存储配额检查
    
    /// 当前已用空间（字节）
    func currentUsage() -> UInt64 {
        return calculateSize(of: playedDir) + calculateSize(of: downloadsDir)
    }
    
    /// 沙盒剩余可用空间
    func availableSpace() -> UInt64 {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let values = try? docs.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return UInt64(values?.volumeAvailableCapacity ?? 0)
    }
    
    /// 是否需要清理（超过配额）
    func needsCleanup(quotaBytes: UInt64) -> Bool {
        currentUsage() >= quotaBytes
    }
    
    /// LRU 清理最旧的文件直到低于配额
    func cleanupTo(quotaBytes: UInt64) {
        var files = listFiles()
        
        // 从最旧开始删
        while currentUsage() > quotaBytes, let oldest = files.popLast() {
            deleteFile(oldest)
        }
    }
    
    // MARK: - 文件操作
    
    func moveToPlayed(_ fileURL: URL) -> URL {
        let srcDir = fileURL.deletingLastPathComponent()
        let oldName = fileURL.lastPathComponent
        let dest = playedDir.appendingPathComponent(fileURL.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            // 重名 → 加序号
            let name = fileURL.deletingPathExtension().lastPathComponent
            let ext = fileURL.pathExtension
            var i = 1
            var candidate = dest
            while fm.fileExists(atPath: candidate.path) {
                candidate = playedDir.appendingPathComponent("\(name) (\(i)).\(ext)")
                i += 1
            }
            if fm.fileExists(atPath: fileURL.path) {
                try? fm.moveItem(at: fileURL, to: candidate)
            }
            // 迁移 manifest 条目（如果存在），必要时更新文件名
            let integrity = WatchIntegrityChecker(storage: self)
            var srcDict = integrity.loadManifest(for: srcDir)
            if var entry = srcDict.removeValue(forKey: oldName) {
                entry = DownloadManifestEntry(
                    fileName: candidate.lastPathComponent,
                    expectedBytes: entry.expectedBytes,
                    actualBytes: entry.actualBytes,
                    sourceURL: entry.sourceURL,
                    downloadedAt: entry.downloadedAt,
                    etag: entry.etag,
                    quickFingerprint: entry.quickFingerprint
                )
                var dstDict = integrity.loadManifest(for: playedDir)
                dstDict[entry.fileName] = entry
                integrity.saveManifest(Array(srcDict.values), for: srcDir)
                integrity.saveManifest(Array(dstDict.values), for: playedDir)
            }
            return candidate
        }
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.moveItem(at: fileURL, to: dest)
        }
        // 迁移 manifest 条目
        let integrity = WatchIntegrityChecker(storage: self)
        var srcDict = integrity.loadManifest(for: srcDir)
        if let entry = srcDict.removeValue(forKey: oldName) {
            var dstDict = integrity.loadManifest(for: playedDir)
            dstDict[entry.fileName] = entry
            integrity.saveManifest(Array(srcDict.values), for: srcDir)
            integrity.saveManifest(Array(dstDict.values), for: playedDir)
        }
        return dest
    }
    
    func deleteFile(_ file: WatchMediaFile) {
        let url = URL(fileURLWithPath: file.filePath)
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
        // 删除时同步清理 manifest，避免残留在 manifest 中的条目使"未知"文件继续显示
        let dir = url.deletingLastPathComponent()
        let integrity = WatchIntegrityChecker(storage: self)
        integrity.removeManifest(fileName: file.fileName, from: dir)
    }

    /// 重命名（同目录，保留原扩展名）。
    /// 返回新文件 URL；名称为空/含非法字符清洗后为空/同名冲突/移动失败 → 返回 nil；
    /// 新名与旧名相同 → 返回原 URL（无操作）。
    @discardableResult
    func renameFile(_ file: WatchMediaFile, toNewStem rawStem: String) -> URL? {
        let srcURL = URL(fileURLWithPath: file.filePath)
        let dir = srcURL.deletingLastPathComponent()
        let ext = srcURL.pathExtension
        // 清洗：去首尾空白，剔除路径分隔符（防目录穿越）
        let stem = rawStem
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard !stem.isEmpty else { return nil }
        let newName = ext.isEmpty ? stem : "\(stem).\(ext)"
        guard newName != file.fileName else { return srcURL }
        let dest = dir.appendingPathComponent(newName)
        guard !fm.fileExists(atPath: dest.path) else {
            print("✏️ [Storage] 重命名冲突，目标已存在: \(newName)")
            return nil
        }
        do {
            try fm.moveItem(at: srcURL, to: dest)
        } catch {
            print("✏️ [Storage] 重命名失败: \(file.fileName) → \(newName), error=\(error)")
            return nil
        }
        // manifest 迁移（同目录，按新文件名重写 key；无 manifest 条目则跳过）
        let integrity = WatchIntegrityChecker(storage: self)
        var dict = integrity.loadManifest(for: dir)
        if let entry = dict.removeValue(forKey: file.fileName) {
            dict[newName] = DownloadManifestEntry(
                fileName: newName,
                expectedBytes: entry.expectedBytes,
                actualBytes: entry.actualBytes,
                sourceURL: entry.sourceURL,
                downloadedAt: entry.downloadedAt,
                etag: entry.etag,
                quickFingerprint: entry.quickFingerprint
            )
            integrity.saveManifest(Array(dict.values), for: dir)
        }
        print("✏️ [Storage] 重命名: \(file.fileName) → \(newName)")
        return dest
    }
    
    func deleteTmpFiles() {
        if let urls = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
            for url in urls {
                try? fm.removeItem(at: url)
            }
        }
    }
    
    // MARK: - Helpers
    
    private func calculateSize(of directory: URL) -> UInt64 {
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        
        var total: UInt64 = 0
        for url in urls {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += UInt64(size)
            }
        }
        return total
    }
    
    /// Downloads 目录
    var downloadsDirectory: URL { downloadsDir }
    
    /// Tmp 目录
    var tmpDirectory: URL { tmpDir }
    
    /// Played 目录
    var playedDirectory: URL { playedDir }
}
