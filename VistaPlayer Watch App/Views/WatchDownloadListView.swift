//
//  WatchDownloadListView.swift
//  VistaPlayer Watch App
//
//  下载页：扫描 Mac Server 文件列表 + 发起下载 + 显示下载进度
//

import SwiftUI

struct WatchDownloadListView: View {
    @EnvironmentObject var appModel: WatchAppModel
    @EnvironmentObject var downloader: WatchFileDownloadManager
    @State private var remoteFiles: [RemoteFileEntry] = []
    @State private var isScanning = false
    @State private var scanError: String?
    
    var body: some View {
        NavigationStack {
            List {
                // Server 配置入口
                Section {
                    serverConfigRow
                } header: {
                    Text("Mac Server")
                } footer: {
                    Text(L("在 Mac 上启动：python3 -m http.server 8000"))
                        .font(.caption2)
                }
                
                // 扫描结果
                Section {
                    if remoteFiles.isEmpty && !isScanning {
                        Text(L("尚未扫描 Mac Server"))
                            .foregroundStyle(.secondary)
                    } else if isScanning {
                        HStack {
                            ProgressView()
                            Text(L("扫描中..."))
                        }
                    } else if let error = scanError {
                        Text(error)
                            .foregroundStyle(.red)
                    } else {
                        // 一键下载全部（自动跳过已下载 / 下载中的文件）
                        downloadAllRow
                        ForEach(remoteFiles) { entry in
                            remoteFileRow(for: entry)
                        }
                    }
                } header: {
                    Text(L("远端文件"))
                }
                
                // 下载中
                Section {
                    if downloader.tasks.isEmpty {
                        Text(L("没有下载任务"))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(downloader.tasks) { task in
                            DownloadTaskRow(task: task)
                        }
                    }
                } header: {
                    Text(L("下载任务"))
                }
            }
            .navigationTitle(L("下载"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
    
    // MARK: - Server Row
    
    private var serverConfigRow: some View {
        HStack {
            Image(systemName: "desktopcomputer")
                .foregroundStyle(.orange)
            
            VStack(alignment: .leading, spacing: 2) {
                if let url = appModel.settings.macServerURL {
                    Text(url.absoluteString)
                        .font(.caption)
                    Text(L("点击扫描 Mac Server 文件"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(L("未配置"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(L("去设置页输入 Mac Server 地址"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
            
            Button {
                if appModel.settings.macServerURL != nil {
                    Task { await scanServer() }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16))
            }
        }
    }
    
    // MARK: - Remote File Row

    /// 远端文件的下载状态（决定行的可点击性与尾部图标）
    private enum RemoteDownloadStatus {
        case none         // 未下载：可点击
        case downloading  // 排队/下载中：置灰不可点
        case downloaded   // 已在本地库：显示已下载，不可点
    }

    /// 判定远端文件当前状态：进行中的任务 > 本地库已存在 > 会话内已完成
    private func downloadStatus(for entry: RemoteFileEntry) -> RemoteDownloadStatus {
        if downloader.tasks.contains(where: { $0.fileName == entry.name && $0.state.isActive }) {
            return .downloading
        }
        // 下载完成后 onTaskCompleted → refreshLocalFiles，localFiles 即包含该文件
        if appModel.localFiles.contains(where: { $0.fileName == entry.name }) {
            return .downloaded
        }
        // localFiles 刷新前的瞬时窗口：会话内已完成任务也算已下载
        if downloader.tasks.contains(where: { $0.fileName == entry.name && $0.state.isComplete }) {
            return .downloaded
        }
        return .none
    }

    /// 用 URLComponents 稳健地拼出完整下载 URL
    private func resolveFileURL(path: String, serverURL: URL) -> URL? {
        var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        // path 可能已被 percent-encoded（如 %20），先 decode 一次避免双重编码
        let decodedPath = path.removingPercentEncoding ?? path
        // 设置 .path 会由 URLComponents 负责唯一一次编码
        components.path = decodedPath.hasPrefix("/") ? decodedPath : "/" + decodedPath
        return components.url
    }
    private func remoteFileRow(for entry: RemoteFileEntry) -> some View {
        let status: RemoteDownloadStatus = entry.isDirectory ? .none : downloadStatus(for: entry)
        let tappable = status == .none

        return HStack {
            Image(systemName: entry.isDirectory ? "folder" : "film")
                .foregroundStyle(entry.isDirectory ? AnyShapeStyle(.secondary) : AnyShapeStyle(tappable ? Color.orange : Color.secondary))

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.caption)
                    .foregroundStyle(tappable ? WatchTheme.textPrimary : WatchTheme.textTertiary)

                if !entry.isDirectory, let size = entry.size {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if !entry.isDirectory {
                switch status {
                case .none:
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.orange)
                case .downloading:
                    HStack(spacing: 3) {
                        ProgressView()
                            .scaleEffect(0.6)
                        Text(L("下载中"))
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                case .downloaded:
                    Label(L("已下载"), systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // 下载中 / 已下载 → 不响应点击，防止重复触发下载
            guard tappable else { return }
            guard let serverURL = appModel.settings.macServerURL,
                  let fileURL = resolveFileURL(path: entry.path, serverURL: serverURL) else {
                print("⚠️ [Download] 无法构造 URL: path=\(entry.path)")
                return
            }
            print("▶️ [Download] 开始下载: \(fileURL.absoluteString)")
            _ = downloader.download(fileURL: fileURL, fileName: entry.name)
        }
    }
    
    // MARK: - 一键下载全部

    /// 待下载数量（未下载且不在下载中的远端媒体文件）
    private var pendingDownloadCount: Int {
        remoteFiles.filter { !$0.isDirectory && downloadStatus(for: $0) == .none }.count
    }

    private var downloadAllRow: some View {
        let pending = pendingDownloadCount
        return Button(action: { /* no-op；命中测试用 onTapGesture */ }) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(pending > 0 ? Color.orange : Color.secondary)
                Text(pending > 0 ? String(format: L("下载全部音视频（%lld 个）"), pending) : L("全部已下载"))
                    .font(.caption)
                    .foregroundStyle(pending > 0 ? WatchTheme.textPrimary : WatchTheme.textTertiary)
                Spacer()
                if downloader.isDownloading {
                    ProgressView()
                        .scaleEffect(0.6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard pending > 0 else { return }
                downloadAll()
            }
        }
        .buttonStyle(.plain)
    }

    /// 一键下载：遍历远端文件，跳过 已下载/下载中，逐个入队（download() 内部有同名去重兜底）
    private func downloadAll() {
        guard let serverURL = appModel.settings.macServerURL else { return }
        let pending = remoteFiles.filter { !$0.isDirectory && downloadStatus(for: $0) == .none }
        var started = 0
        for entry in pending {
            guard let fileURL = resolveFileURL(path: entry.path, serverURL: serverURL) else { continue }
            _ = downloader.download(fileURL: fileURL, fileName: entry.name)
            started += 1
        }
        print("▶️ [Download] 一键下载全部：新增 \(started) 个任务（并发上限 3，超出自动排队）")
    }

    // MARK: - Scan

    private func scanServer() async {
        guard let serverURL = appModel.settings.macServerURL else { return }

        await MainActor.run {
            isScanning = true
            scanError = nil
            remoteFiles = []
        }

        do {
            // 优先请求 /api/files（VistaPlayer Mac Server 的 JSON API）
            let apiURL = serverURL.appendingPathComponent("api/files")
            let (data, response) = try await URLSession.shared.data(from: apiURL)

            if let httpResponse = response as? HTTPURLResponse,
               httpResponse.statusCode == 200 {
                // VistaPlayer JSON 格式：{ "path": "/", "items": [...] }
                if let wrapper = try? JSONDecoder().decode(RemoteFileListResponse.self, from: data) {
                    await MainActor.run {
                        remoteFiles = wrapper.items.filter { !$0.isDirectory }
                        isScanning = false
                        if remoteFiles.isEmpty {
                            scanError = L("Mac Server 上没有可播放的媒体文件")
                        }
                    }
                    return
                }
                // 兼容：直接的 JSON 数组格式
                if let array = try? JSONDecoder().decode([RemoteFileEntry].self, from: data) {
                    await MainActor.run {
                        remoteFiles = array.filter { !$0.isDirectory }
                        isScanning = false
                    }
                    return
                }
            }

            // fallback：请求根目录解析 Python http.server 的 HTML 目录列表
            let (htmlData, htmlResponse) = try await URLSession.shared.data(from: serverURL)
            if let httpResp = htmlResponse as? HTTPURLResponse, httpResp.statusCode == 200 {
                let files = parsePythonHTMLOutline(data: htmlData, baseURL: serverURL)
                await MainActor.run {
                    remoteFiles = files
                    isScanning = false
                    if remoteFiles.isEmpty {
                        scanError = L("无法解析服务器内容。Mac Server 推荐使用 VistaPlayer 配套脚本。")
                    }
                }
            } else {
                await MainActor.run {
                    scanError = L("服务器返回错误")
                    isScanning = false
                }
            }
        } catch {
            await MainActor.run {
                scanError = String(format: L("连接失败：%@"), error.localizedDescription)
                isScanning = false
            }
        }
    }
    
    // MARK: - Python HTML 解析
    
    private func parsePythonHTMLOutline(data: Data, baseURL: URL) -> [RemoteFileEntry] {
        guard let html = String(data: data, encoding: .utf8) else { return [] }
        
        var entries: [RemoteFileEntry] = []
        let pattern = #"<a[^>]*href="([^"]+)"[^>]*>([^<]+)</a>\s*(\d+-\d+-\d+\s+\d+:\d+\s+(\d+))?"#
        
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            let matches = regex.matches(in: html, range: range)
            
            for match in matches {
                guard let hrefRange = Range(match.range(at: 1), in: html),
                      let nameRange = Range(match.range(at: 2), in: html) else { continue }
                
                let href = String(html[hrefRange])
                let name = String(html[nameRange])
                
                if name == "Parent Directory" || href.hasPrefix("?") || href.hasPrefix("/") { continue }
                
                let isDir = href.hasSuffix("/")
                let sizeRange = match.range(at: 4)
                let size = sizeRange.location != NSNotFound
                    ? Int(html[Range(sizeRange, in: html)!])
                    : nil
                
                entries.append(RemoteFileEntry(
                    name: name,
                    path: href,
                    isDirectory: isDir,
                    size: size
                ))
            }
        }
        
        return entries
    }
}

// MARK: - Download Task Row

/// 单个下载任务行：@ObservedObject 直接订阅 task.state，
/// 进度条 / 百分比随 URLSession 回调实时刷新（不依赖 tasks 数组整体变化）
private struct DownloadTaskRow: View {
    @ObservedObject var task: WatchDownloadTask

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.orange)

                Text(task.fileName)
                    .font(.caption)
                    .lineLimit(1)

                Spacer()

                if case .completed = task.state {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if case .failed = task.state {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                } else if case .downloading = task.state {
                    ProgressView()
                        .scaleEffect(0.6)
                }
            }

            // 进度条（服务器未返回 Content-Length 时 progress = -1，显示不定态条）
            if case .downloading(let progress, let downloaded, let total) = task.state {
                if progress >= 0 {
                    ProgressView(value: min(progress, 1))
                        .progressViewStyle(.linear)
                        .tint(.orange)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(.orange)
                }

                HStack {
                    Text(ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .binary))
                    if total > 0 {
                        Text("/")
                        Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .binary))
                    }
                    Spacer()
                    if progress >= 0 {
                        Text("\(Int(progress * 100))%")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            } else if case .completed = task.state {
                Text(L("下载完成"))
                    .font(.caption2)
                    .foregroundStyle(.green)
            } else if case .failed(let error) = task.state {
                Text(error.localizedDescription)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }
}

// MARK: - Remote File Model

/// VistaPlayer Mac Server /api/files 响应包装
struct RemoteFileListResponse: Codable {
    let path: String?
    let items: [RemoteFileEntry]
}

struct RemoteFileEntry: Identifiable, Codable, Hashable {
    let name: String
    let path: String  // 相对路径，如 "/movie.mp4"
    let isDirectory: Bool
    let size: Int?

    var id: String { path }
}
