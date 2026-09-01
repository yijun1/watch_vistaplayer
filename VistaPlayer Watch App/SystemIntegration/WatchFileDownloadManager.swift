//
//  WatchFileDownloadManager.swift
//  VistaPlayer Watch App
//
//  URLSession HTTP 下载 —— 从 Mac Server 下载视频文件到 watch
//

import Foundation
import WatchKit
import Combine

extension URLSessionTask {
    /// 从 HTTP 响应头读取指定字段（大小写不敏感）。
    /// value(forHTTPHeaderField:) 在各版本 watchOS 都可用；这里不做 availability 判断，
    /// 直接走 allHeaderFields 遍历保证行为一致 + 消除 watchOS 13 不存在的 warning。
    func httpHeader(_ name: String) -> String? {
        guard let r = response as? HTTPURLResponse else { return nil }
        // HTTPURLResponse.value(forHTTPHeaderField:) 自 iOS 2.0+ / watchOS 全部版本存在。
        if let direct = r.value(forHTTPHeaderField: name) { return direct }
        // 兜底：遍历 allHeaderFields（某些服务器返回非规范大小写时更稳）
        for (k, v) in r.allHeaderFields {
            guard let ks = k as? String, let vs = v as? String else { continue }
            if ks.caseInsensitiveCompare(name) == .orderedSame { return vs }
        }
        return nil
    }
}

/// 下载任务状态
enum WatchDownloadState {
    case queued
    case downloading(progress: Double, bytesDownloaded: Int64, totalBytes: Int64)
    case paused
    case completed(localURL: URL)
    case failed(error: Error)
}

/// 单个下载任务
final class WatchDownloadTask: Identifiable, ObservableObject {
    let id = UUID()
    let remoteURL: URL
    let fileName: String
    
    @Published var state: WatchDownloadState = .queued
    var task: URLSessionDownloadTask?
    
    init(remoteURL: URL, fileName: String) {
        self.remoteURL = remoteURL
        self.fileName = fileName
    }
}

/// 下载管理器
final class WatchFileDownloadManager: NSObject, ObservableObject {
    
    @Published private(set) var tasks: [WatchDownloadTask] = []
    @Published var isDownloading: Bool = false

    /// 下载完成回调（用于通知上层刷新本地文件列表）
    var onTaskCompleted: ((WatchDownloadTask) -> Void)?

    private var session: URLSession!
    private let storage = WatchStorageManager()
    /// 最大并发下载数：一个文件占一条线程/连接，最多 3 个文件同时下载
    private let maxConcurrent = 3
    
    private var activeTasks = 0
    
    override init() {
        super.init()
        
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = false
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        // 默认每主机连接数有限（iOS/watchOS 通常为 4），保证 3 并发下载不被卡住
        config.httpMaximumConnectionsPerHost = 4
        
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }
    
    // MARK: - 公共 API
    
    /// 从 Mac Server 下载单个文件
    func download(fileURL: URL, fileName: String) -> WatchDownloadTask {
        // 防重：同名文件已有 排队/下载中 的任务 → 直接复用，避免重复下载同一文件
        if let existing = tasks.first(where: { $0.fileName == fileName && $0.state.isActive }) {
            print("⏭️ [Download] 跳过重复下载（任务已存在）: \(fileName)")
            return existing
        }
        let task = WatchDownloadTask(remoteURL: fileURL, fileName: fileName)
        tasks.append(task)
        startNextIfPossible()
        return task
    }
    
    /// 批量下载（Mac Server 扫描结果）
    func downloadBatch(from serverURL: URL, relativePaths: [String]) -> [WatchDownloadTask] {
        var newTasks: [WatchDownloadTask] = []
        for path in relativePaths {
            guard let url = URL(string: path, relativeTo: serverURL) else { continue }
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            let task = download(fileURL: url, fileName: fileName)
            newTasks.append(task)
        }
        return newTasks
    }
    
    func cancel(_ task: WatchDownloadTask) {
        task.task?.cancel()
        tasks.removeAll { $0.id == task.id }
    }
    
    func cancelAll() {
        for task in tasks {
            task.task?.cancel()
        }
        tasks.removeAll()
    }
    
    // MARK: - Queue
    
    private func startNextIfPossible() {
        // 填满所有空闲并发槽：批量入队时一次性起 3 个；
        // 单个任务完成/失败腾出位置时补位一个
        while activeTasks < maxConcurrent,
              let next = tasks.first(where: {
                  if case .queued = $0.state { return true }
                  return false
              }) {
            start(next)
        }
    }
    
    private func start(_ task: WatchDownloadTask) {
        activeTasks += 1
        task.state = .downloading(progress: 0, bytesDownloaded: 0, totalBytes: 0)
        let sessionTask = session.downloadTask(with: task.remoteURL)
        task.task = sessionTask
        sessionTask.resume()
        isDownloading = true
    }
}

// MARK: - URLSessionDownloadDelegate

extension WatchFileDownloadManager: URLSessionDownloadDelegate {
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        Task { @MainActor in
            guard let task = tasks.first(where: { $0.task === downloadTask }) else { return }
            let progress = totalBytesExpectedToWrite > 0
                ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
                : -1  // 未知大小
            task.state = .downloading(
                progress: progress,
                bytesDownloaded: totalBytesWritten,
                totalBytes: totalBytesExpectedToWrite
            )
        }
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // 移动到 Downloads 目录
        let destDir = storage.downloadsDirectory
        // lastPathComponent 返回编码后的字符串（如 All%20I%20Have.flac），需 decode
        let rawName = downloadTask.originalRequest?.url?.lastPathComponent ?? UUID().uuidString
        let fileName = rawName.removingPercentEncoding ?? rawName
        let destURL = destDir.appendingPathComponent(fileName)

        let fm = FileManager.default
        try? fm.removeItem(at: destURL)  // 重名覆盖

        do {
            try fm.moveItem(at: location, to: destURL)

            // —— 计算完整性信息并写入 manifest ——
            // 1. Content-Length (totalBytesExpectedToWrite，-1 表示 unknown/chunked)
            let expectedBytes = downloadTask.countOfBytesExpectedToReceive > 0
                ? downloadTask.countOfBytesExpectedToReceive
                : Int64(-1)

            // 2. 实际磁盘大小
            let actualAttrs = try? fm.attributesOfItem(atPath: destURL.path)
            let actualBytes = (actualAttrs?[.size] as? NSNumber)?.int64Value ?? Int64(-1)

            // 3. 大小一致性校验：如果服务器返回了 Content-Length，必须严格一致
            if expectedBytes > 0, actualBytes != expectedBytes {
                print("⚠️ [Integrity] 下载后大小不一致: \(fileName) expected=\(expectedBytes), actual=\(actualBytes)")
                // 标记为下载失败，但保留文件供用户手动删除/重试
                let integrity = WatchIntegrityChecker(storage: storage)
                let entry = DownloadManifestEntry(
                    fileName: fileName,
                    expectedBytes: expectedBytes,
                    actualBytes: actualBytes,
                    sourceURL: downloadTask.originalRequest?.url?.absoluteString,
                    downloadedAt: Date(),
                    etag: downloadTask.httpHeader("ETag"),
                    quickFingerprint: WatchIntegrityChecker.quickFingerprint(of: destURL)
                )
                integrity.upsert(entry: entry, for: destURL)

                Task { @MainActor in
                    guard let task = tasks.first(where: { $0.task === downloadTask }) else { return }
                    let desc = String(format: L("下载后大小不匹配（服务器期望 %lld，实际 %lld）"), expectedBytes, actualBytes)
                    task.state = .failed(error: NSError(domain: "VistaPlayer.Integrity",
                                                        code: 1001,
                                                        userInfo: [NSLocalizedDescriptionKey: desc]))
                    activeTasks -= 1
                    isDownloading = activeTasks > 0
                    startNextIfPossible()
                }
                return
            }

            // 4. 容器 magic bytes 快速校验（防止扩展名错误、截断 HTML 404 被当成音频保存）
            let (magicOK, why) = WatchIntegrityChecker.checkContainerMagic(url: destURL)
            if !magicOK {
                print("⚠️ [Integrity] 容器头校验失败: \(fileName) — \(why ?? "未知")")
                let integrity = WatchIntegrityChecker(storage: storage)
                let entry = DownloadManifestEntry(
                    fileName: fileName,
                    expectedBytes: expectedBytes,
                    actualBytes: actualBytes,
                    sourceURL: downloadTask.originalRequest?.url?.absoluteString,
                    downloadedAt: Date(),
                    etag: downloadTask.httpHeader("ETag"),
                    quickFingerprint: WatchIntegrityChecker.quickFingerprint(of: destURL)
                )
                integrity.upsert(entry: entry, for: destURL)

                Task { @MainActor in
                    guard let task = tasks.first(where: { $0.task === downloadTask }) else { return }
                    let desc = String(format: L("容器校验失败：%@"), why ?? L("未知格式"))
                    task.state = .failed(error: NSError(domain: "VistaPlayer.Integrity",
                                                        code: 1002,
                                                        userInfo: [NSLocalizedDescriptionKey: desc]))
                    activeTasks -= 1
                    isDownloading = activeTasks > 0
                    startNextIfPossible()
                }
                return
            }

            // 5. 所有校验通过 → 先落盘 manifest（写到原始 Downloads 根目录），
            //    然后按扩展名分类归档（ Downloads/Audio | Video | Other 子目录），
            //    manifest 同步跨目录迁移（storage.organizeDownloadedFile 内部负责）。
            let integrityPre = WatchIntegrityChecker(storage: storage)
            let entry = DownloadManifestEntry(
                fileName: fileName,
                expectedBytes: expectedBytes,
                actualBytes: actualBytes,
                sourceURL: downloadTask.originalRequest?.url?.absoluteString,
                downloadedAt: Date(),
                etag: downloadTask.httpHeader("ETag"),
                quickFingerprint: WatchIntegrityChecker.quickFingerprint(of: destURL)
            )
            integrityPre.upsert(entry: entry, for: destURL)

            // —— 分类归档（返回真正的新 URL）：用户体验上"下载完自动出现在音频/视频两个列表"
            let finalURL = storage.organizeDownloadedFile(original: destURL)
            let finalDir = finalURL.deletingLastPathComponent()
            // 如果 organize 真的跨目录迁移了（且新文件名不同），manifest 要在目标目录再补一次
            if finalURL.standardizedFileURL != destURL.standardizedFileURL {
                let movedFileName = finalURL.lastPathComponent
                if movedFileName != fileName || finalDir != destDir {
                    let integrityPost = WatchIntegrityChecker(storage: storage)
                    var dst = integrityPost.loadManifest(for: finalDir)
                    dst[movedFileName] = DownloadManifestEntry(
                        fileName: movedFileName,
                        expectedBytes: entry.expectedBytes,
                        actualBytes: entry.actualBytes,
                        sourceURL: entry.sourceURL,
                        downloadedAt: entry.downloadedAt,
                        etag: entry.etag,
                        quickFingerprint: entry.quickFingerprint
                    )
                    integrityPost.saveManifest(Array(dst.values), for: finalDir)
                }
            }

            print("✅ [Download] 文件已保存: \(finalURL.path) (size=\(actualBytes), container=✓, category=\(finalDir.lastPathComponent))")
            Task { @MainActor in
                guard let task = tasks.first(where: { $0.task === downloadTask }) else { return }
                task.state = .completed(localURL: finalURL)
                activeTasks -= 1
                isDownloading = activeTasks > 0
                onTaskCompleted?(task)
                startNextIfPossible()
            }
        } catch {
            print("❌ [Download] 保存失败: \(error.localizedDescription)")
            Task { @MainActor in
                guard let task = tasks.first(where: { $0.task === downloadTask }) else { return }
                task.state = .failed(error: error)
                activeTasks -= 1
                isDownloading = activeTasks > 0
                startNextIfPossible()
            }
        }
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            guard let task = tasks.first(where: { $0.task === task }) else { return }
            if let error = error {
                if case .failed = task.state { return }
                task.state = .failed(error: error)
                activeTasks -= 1
                isDownloading = activeTasks > 0
                startNextIfPossible()
            }
        }
    }
}

// MARK: - Helpers

extension WatchDownloadState {
    var progress: Double {
        switch self {
        case .downloading(let p, _, _): return p
        default: return 0
        }
    }
    
    var localURL: URL? {
        switch self {
        case .completed(let url): return url
        default: return nil
        }
    }
    
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }

    /// 是否进行中（排队 / 下载中 / 暂停）—— UI 置灰与防重复下载据此判断
    var isActive: Bool {
        switch self {
        case .queued, .downloading, .paused: return true
        default: return false
        }
    }
    
    var isComplete: Bool {
        if case .completed = self { return true }
        return false
    }
}
