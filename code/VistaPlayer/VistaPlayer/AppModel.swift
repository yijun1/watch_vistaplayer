import Combine
import DesignSystem
import Foundation
import MediaSources
import MPVCore
import PlayerKit
import SwiftData
import SwiftUI
import UIKit

/// App 装配层：PlayerCore + MPVPlaybackEngine + GLESVideoRenderer + 历史记录。
/// UI 只与 `core`（PlayerCore）交互（§2）；本类负责引擎生命周期与断点续播。
@MainActor
final class AppModel: ObservableObject {

    let core = PlayerCore()
    let osd = OSDManager()
    /// 应用偏好（§7）；引擎初始化 option 与轨道/循环偏好都从这里取。
    let settings = AppSettings()
    let container: ModelContainer
    private(set) lazy var history = HistoryStore(context: container.mainContext)

    /// libmpv 初始化失败时保持 nil，页面照常渲染（引擎缺失路径有单测覆盖）。
    private(set) var engine: MPVPlaybackEngine?
    /// 渲染后端；PlayerView 将其注入 VideoRenderView。
    private(set) var renderer: GLESVideoRenderer?
    /// 缩略图磁盘缓存（§7 LRU）。
    let thumbnailCache = ThumbnailCache()

    /// 当前文件的抽帧器（独立 mpv 实例，§4 缩略图预览）；关闭播放时销毁。
    private var thumbnailExtractor: ThumbnailExtractor?

    /// 历史卡片抽帧器（懒创建，常驻复用）；串行队列见 `historyThumbnail(for:)`。
    private var historyExtractor: ThumbnailExtractor?
    private var historyExtractionChain: Task<UIImage?, Never>?

    /// 本地文件源（§5）：浏览 tab 的文件夹浏览；根目录 bookmark 持久化到 UserDefaults。
    let localSource = LocalSource()
    /// Wi-Fi 上传服务（§5）：局域网浏览器直传文件到 Documents。
    let wifiUpload = WiFiUploadServer()
    /// 已保存的 SMB/WebDAV 服务器（§5）。
    let remoteServers = RemoteServerStore()
    /// stream_cb 流工厂注册表：vpsmb scheme → SMB 阻塞读流（init 时注册 provider）。
    let streamRegistry = MPVStreamRegistry()
    /// vpsmb URL → Endpoint 的线程安全快照（provider 在 mpv demux 线程上只读它）。
    private let smbEndpointCache = SMBEndpointCache()
    /// 已授权根目录（镜像 localSource.roots，@Published 驱动 UI）。
    @Published private(set) var localRoots: [URL] = []

    private static let localRootBookmarksKey = "localSource.rootBookmarks"

    @Published var isPlayerPresented = false
    /// 本次播放会话的首个文件（断点恢复的查询入口）；连播后的在播文件用 `playingURL`。
    @Published private(set) var currentURL: URL?

    /// 实际在播文件的 URL：播放列表连播后 core.currentIndex 已推进，
    /// 进度落盘/清断点/缩略图缓存键必须以在播项为准，否则会写坏首文件的历史数据。
    private var playingURL: URL? {
        if let index = core.currentIndex, core.playlist.indices.contains(index) {
            return core.playlist[index]
        }
        return currentURL
    }

    /// 抽帧器当前打开的文件（连播切集后与 playingURL 比对，按需重开）。
    private var thumbnailExtractorURL: URL?

    /// 当前持有安全域授权的文件（关闭播放时释放）。
    private var accessedURL: URL?
    private var cancellables: Set<AnyCancellable> = []
    private var autosaveTask: Task<Void, Never>?
    /// 本次会话是否需要恢复断点（fileLoaded 事件到达时执行一次）。
    private var pendingResumePosition: TimeInterval?

    // MARK: 系统集成（§6）

    /// 音频会话（后台音频/中断/路由）；进入播放时激活。
    private let audioSession = AudioSessionManager()
    /// 锁屏/控制中心；init 时建立，常驻观察 core.info。
    private var nowPlaying: NowPlayingController?
    /// 画中画（§6 spike）；设备不支持或引擎缺失时为 nil。
    private(set) var pip: PiPController?
    /// PiP 激活中（主播放窗已收起）；RootTabView 据此挂隐藏渲染宿主续命。
    @Published private(set) var pipActive = false
    /// 后台纯音频模式标记：回前台时恢复视频轨。
    private var audioOnlyInBackground = false
    /// 中断前是否在播放（决定中断结束后是否恢复）。
    private var wasPlayingBeforeInterruption = false

    init() {
        // SwiftData 容器失败时降级为内存存储，不阻断播放主功能。
        if let persistent = try? ModelContainer(for: PlaybackHistoryItem.self) {
            container = persistent
        } else {
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            container = try! ModelContainer(for: PlaybackHistoryItem.self, configurations: config)
        }
        wireRemoteServers()
        assembleEngine()
        // stream_cb 协议注册须在引擎初始化之后、首个 vpsmb loadfile 之前（§5）。
        engine?.registerStreamProtocol(SMBSource.streamScheme, registry: streamRegistry)
        syncCorePreferences()
        // 恢复上次的界面语言选择（§7 运行期切换）。
        RuntimeLocalization.apply(settings.appLanguage)
        restoreLocalRoots()
        observeEvents()
        nowPlaying = NowPlayingController(core: core)
        wireAudioSession()
        // 设置页改动实时同步运行期偏好（循环模式/语言级联）。
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.syncCorePreferences()
                    // 界面语言运行期切换（重定向 Bundle 查表）。
                    if let settings = self?.settings {
                        RuntimeLocalization.apply(settings.appLanguage)
                    }
                    // 转发变更（界面语言等需根视图重建）。
                    self?.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
        // Wi-Fi 上传状态变化转发（地址/运行状态驱动设置页刷新）。
        wifiUpload.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// 运行期偏好同步：循环模式 + 语言级联偏好。
    private func syncCorePreferences() {
        core.loopMode = settings.loopMode
        core.preferredAudioLanguages = settings.preferredAudioLanguages
        core.preferredSubtitleLanguages = settings.preferredSubtitleLanguages
    }

    // MARK: - 引擎装配

    private func assembleEngine() {
        do {
            let engine = try MPVPlaybackEngine(
                hwdecChain: settings.hardwareDecoding ? MPVPlaybackEngine.hwdecFallbackChain : ["no"],
                options: settings.mpvInitOptions
            )
            let renderer = GLESVideoRenderer()
            try engine.withMPVHandle { handle in
                try renderer.createRenderContext(mpv: handle)
            }
            self.engine = engine
            self.renderer = renderer
            core.engine = engine
            if PiPController.isSupported {
                let controller = PiPController(core: core, renderer: renderer)
                // PiP 生命周期驱动主播放窗收放（§6）：拉起小窗即收起全屏播放器
                // 回到媒体库；小窗恢复/关闭时唤回（closePlayer 后 currentURL 为 nil，
                // 不会误唤回）。渲染由 RootTabView 的隐藏宿主续命，帧源不断。
                controller.onActiveChanged = { [weak self] active in
                    guard let self else { return }
                    PiPDebugLog.log("[PiP] appModel: activeChanged=\(active)")
                    pipActive = active
                    if active {
                        isPlayerPresented = false
                    } else {
                        if currentURL != nil {
                            isPlayerPresented = true
                        }
                        checkVideoTrackAfterPiPStop()
                    }
                }
                controller.onRestoreRequested = { [weak self] in
                    guard let self, currentURL != nil else { return }
                    PiPDebugLog.log("[PiP] appModel: restoreRequested")
                    isPlayerPresented = true
                }
                pip = controller
            }
        } catch {
            self.engine = nil
            self.renderer = nil
            pip = nil
        }
    }

    // MARK: - 远端源装配（§5 SMB/WebDAV）

    /// SMB 流协议装配：注册 vpsmb provider + 快照同步 + 列表变更转发 UI。
    private func wireRemoteServers() {
        // provider 闭包运行在 mpv 的 demux 线程（@Sendable），只读 smbEndpointCache
        // 快照，严禁触碰 @MainActor 的 remoteServers。openStream 是同步阻塞连接，
        // demux 线程上允许阻塞（stream_cb.h 的同步语义）。
        streamRegistry.register(scheme: SMBSource.streamScheme) { [smbEndpointCache] url in
            guard let parsed = SMBSource.parse(streamURL: url),
                  let endpoint = smbEndpointCache.endpoint(host: parsed.host, share: parsed.share)
            else { return nil }
            // openStream 只读 item.path；kind 填 video 仅占位。
            let item = MediaItem(
                id: parsed.path,
                name: (parsed.path as NSString).lastPathComponent,
                kind: .video,
                path: parsed.path,
                sourceID: "smb://\(endpoint.host)/\(endpoint.share)"
            )
            guard let stream = try? SMBSource(endpoint: endpoint).openStream(for: item) else { return nil }
            return SMBStreamAdapter(stream: stream)
        }
        refreshSMBEndpointCache()
        // 服务器列表变化（主线程）：重建快照并转发变更驱动 UI 刷新。
        remoteServers.$servers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshSMBEndpointCache()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    /// 用当前 SMB 服务器列表重建 vpsmb 快照（含 Keychain 密码，仅主线程读取）。
    private func refreshSMBEndpointCache() {
        let endpoints = remoteServers.servers
            .filter { $0.kind == .smb }
            .map { server in
                SMBSource.Endpoint(
                    host: server.host,
                    share: server.rootPath,
                    port: server.port,
                    credentials: server.username.isEmpty ? nil : SourceCredentials(
                        username: server.username,
                        password: remoteServers.password(for: server)
                    )
                )
            }
        smbEndpointCache.replace(with: endpoints)
    }

    /// 打开远端条目：解析播放地址后走统一 open(url:)。
    /// SMB 得 vpsmb:// 自定义 scheme（stream_cb 接管数据），WebDAV 为 http(s) 直链。
    func openRemote(item: MediaItem, source: any MediaSource) async {
        do {
            let url = try await source.resolvePlaybackURL(for: item)
            open(url: url)
        } catch {
            osd.show(L("无法打开该文件"), icon: "exclamationmark.triangle")
        }
    }

    // MARK: - 打开 / 关闭

    /// 打开文件并进入播放页。bookmark 为空时自动创建（ picker 授权的 URL 可持久化）。
    func open(url: URL) {
        open(urls: [url])
    }

    /// 打开播放列表（§4 文件夹连播）并从 startIndex 开始；断点恢复只对首个文件生效，
    /// 连播后的进度落盘/清断点均以实际在播项（playingURL）为准。
    func open(urls: [URL], startIndex: Int = 0) {
        guard urls.indices.contains(startIndex) else { return }
        // 播放中直接打开新文件：先把当前进度落盘（否则丢失自上次 5s 自动落盘以来的进度）。
        saveProgress()
        let url = urls[startIndex]
        releaseAccess()
        if url.startAccessingSecurityScopedResource() {
            accessedURL = url
        }
        let bookmark = try? url.bookmarkData()
        let item = history.record(url: url, bookmark: bookmark)
        // 断点有效窗口：>10s 且未接近结尾（30s）；设置里可整体关闭。
        pendingResumePosition = (settings.resumePlayback
            && item.position > 10 && (item.duration == 0 || item.position < item.duration - 30))
            ? item.position
            : nil
        currentURL = url
        isPlayerPresented = true
        OrientationController.shared.enterPlayback()
        audioOnlyInBackground = false
        audioSession.activate()
        Task {
            try? await core.open(urls, startIndex: startIndex)
            // 恢复上次的音轨/字幕轨选择（§4 断点续播）。
            if let aid = item.audioID { core.selectAudioTrack(id: aid) }
            if let sid = item.subtitleID { core.selectSubtitle(id: sid) }
        }
        // 独立抽帧实例（§4 缩略图预览）；失败静默降级为无预览。
        Task {
            if let extractor = try? ThumbnailExtractor() {
                thumbnailExtractor = extractor
                try? await extractor.open(url: url)
                thumbnailExtractorURL = url
            }
        }
        startAutosave()
    }

    /// 进度条拖动预览图：缓存命中直接返回，未命中走抽帧器并落盘。
    func thumbnail(for time: TimeInterval) async -> UIImage? {
        guard let url = playingURL else { return nil }
        let key = ThumbnailCache.key(fileID: HistoryStore.key(for: url), time: time)
        if let data = thumbnailCache.image(for: key), let image = UIImage(data: data) {
            return image
        }
        // 连播切集后抽帧器需重开到在播文件，否则预览的是首文件的帧。
        if thumbnailExtractorURL != url {
            try? await thumbnailExtractor?.open(url: url)
            thumbnailExtractorURL = url
        }
        guard let image = await thumbnailExtractor?.thumbnail(at: time),
              let data = image.jpegData(compressionQuality: 0.7) else { return nil }
        thumbnailCache.store(data, for: key)
        return image
    }

    /// 从历史记录重新打开（书签解析失败时退回裸路径——App 文档目录内文件可直接读）。
    func open(historyItem item: PlaybackHistoryItem) {
        guard let url = resolveURL(for: item) else { return }
        open(url: url)
    }

    /// 历史项 → 可播放 URL：优先 bookmark（stale 自动续期，§5），退回裸路径/网络 URL。
    private func resolveURL(for item: PlaybackHistoryItem) -> URL? {
        if let bookmark = item.bookmark {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale) {
                if isStale, let refreshed = try? url.bookmarkData() {
                    item.bookmark = refreshed // 续期（§5 stale 自动续期）
                }
                return url
            }
        }
        // 唯一键以 / 开头为本地路径，否则是网络流的完整 URL（§5 URL 流）。
        if item.filePath.hasPrefix("/") {
            return URL(fileURLWithPath: item.filePath)
        }
        return URL(string: item.filePath)
    }

    // MARK: - 历史卡片缩略图

    /// 同步查缓存（首帧立即显示，未命中返回 nil 由调用方异步补）。
    func cachedHistoryThumbnail(for item: PlaybackHistoryItem) -> UIImage? {
        guard let url = resolveURL(for: item) else { return nil }
        let key = ThumbnailCache.key(fileID: HistoryStore.key(for: url), time: item.position)
        guard let data = thumbnailCache.image(for: key) else { return nil }
        return UIImage(data: data)
    }

    /// 历史卡片缩略图：缓存未命中时用共享抽帧器串行抽帧（避免并发多个 mpv 实例）。
    /// 网络流不抽帧（代价高），返回 nil 走占位图。
    func historyThumbnail(for item: PlaybackHistoryItem) async -> UIImage? {
        if let cached = cachedHistoryThumbnail(for: item) { return cached }
        guard let url = resolveURL(for: item), url.isFileURL else { return nil }
        let key = ThumbnailCache.key(fileID: HistoryStore.key(for: url), time: item.position)
        let position = item.position
        let previous = historyExtractionChain
        let task = Task<UIImage?, Never> { @MainActor in
            _ = await previous?.value
            guard !Task.isCancelled else { return nil }
            guard let image = await self.extractHistoryFrame(url: url, at: position),
                  let data = image.jpegData(compressionQuality: 0.7) else { return nil }
            self.thumbnailCache.store(data, for: key)
            return image
        }
        historyExtractionChain = task
        return await task.value
    }

    /// 单条抽帧：共享实例按文件 open 后取断点位置帧（取不到则退回 10% 处）。
    private func extractHistoryFrame(url: URL, at position: TimeInterval) async -> UIImage? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if historyExtractor == nil {
            historyExtractor = try? ThumbnailExtractor()
        }
        guard let extractor = historyExtractor else { return nil }
        try? await extractor.open(url: url)
        if let image = await extractor.thumbnail(at: position) { return image }
        return await extractor.thumbnail(at: position > 0 ? 0 : 10)
    }

    /// 系统入口整合（§5）：文件 URL（"打开方式"/隔空投送/文件 App）直接播放。
    func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            open(url: url)
        }
    }

    func closePlayer() {
        saveProgress()
        autosaveTask?.cancel()
        autosaveTask = nil
        core.stop()
        thumbnailExtractor = nil
        thumbnailExtractorURL = nil
        releaseAccess()
        audioSession.deactivate()
        nowPlaying?.clear()
        pip?.stop()
        OrientationController.shared.exitPlayback()
        audioOnlyInBackground = false
        isPlayerPresented = false
        currentURL = nil
    }

    // MARK: - 系统集成（§6）

    /// 中断/路由回调 → 播放控制。中断结束且系统建议恢复时，仅当
    /// 中断前正在播放才续播。
    private func wireAudioSession() {
        audioSession.onInterruptionBegan = { [weak self] in
            guard let self else { return }
            self.wasPlayingBeforeInterruption = self.core.info.state == .playing
            if self.wasPlayingBeforeInterruption {
                self.core.togglePause()
            }
        }
        audioSession.onInterruptionEnded = { [weak self] shouldResume in
            guard let self, shouldResume, self.wasPlayingBeforeInterruption,
                  self.core.info.state == .paused else { return }
            self.wasPlayingBeforeInterruption = false
            self.core.togglePause()
        }
        // 耳机拔出：暂停（iOS 媒体应用通行行为）。
        audioSession.onRouteDisconnected = { [weak self] in
            guard let self, self.core.info.state == .playing else { return }
            self.core.togglePause()
        }
    }

    /// scenePhase 集成（§6 后台音频）：进入后台停 GLES 渲染并切纯音频播放
    /// （后台任何 GPU 调用都会被系统终止；停视频解码同时省电）；
    /// 回前台恢复渲染与视频轨。例外：PiP 激活时必须持续喂帧——
    /// 不切纯音频，改由渲染器换 CPU 软渲染上下文（GPU 后台禁用下的唯一合法帧源）。
    func handleScenePhase(_ phase: ScenePhase) {
        PiPDebugLog.log("[PiP] scenePhase: \(String(describing: phase)) pipActive=\(pipActive) presented=\(isPlayerPresented)")
        switch phase {
        case .background:
            // 后台 socket 会被系统挂起，直接停止服务（回前台按偏好恢复）。
            wifiUpload.stop()
            if pipActive {
                // PiP 激活：主播放窗已收起（isPlayerPresented=false），
                // 保持视频轨与音频播放，渲染切软渲染保小窗有画面。
                // 上下文被 free 后 vid 被 mpv 置 no——SW 上下文就绪后经
                // setString("vid")（后台纯音频同款的已知可用路径）强制重选
                // 视频轨重建输出链，否则软渲染全程黑帧。
                renderer?.enterSoftwarePiPMode { [weak self] in
                    guard let self else { return }
                    engine?.setVideoEnabled(false)
                    engine?.setVideoEnabled(true)
                }
                return
            }
            guard isPlayerPresented else { return }
            renderer?.setRenderingSuspended(true)
            if core.info.state == .playing {
                engine?.setVideoEnabled(false)
                audioOnlyInBackground = true
            }
        case .active:
            wifiUpload.restoreIfNeeded()
            // 若后台期间走过软渲染（或后台退出 SW 时推迟了 GL 重建），
            // 在这里换回 GLES；未进过 SW 模式时为空操作。
            // GL 上下文重建后同样需要重选视频轨（vid 被 free 置 no）。
            renderer?.exitSoftwarePiPMode { [weak self] in
                guard let self else { return }
                PiPDebugLog.log("[PiP] vid at GL restore: selected=%d",
                                engine?.isVideoTrackSelected ?? false)
                engine?.setVideoEnabled(true)
            }
            renderer?.setRenderingSuspended(false)
            if audioOnlyInBackground {
                engine?.setVideoEnabled(true)
                audioOnlyInBackground = false
            }
        default:
            break
        }
    }

    /// PiP 停止（恢复/关闭）后的视频轨健康检查：渲染上下文重建（SW↔GL
    /// 互换）时 mpv 会把 vid 置 no，若恢复路径的重选没落上，主窗会永久
    /// 黑屏（有声音、进度正常——音频链不受影响）。延迟 0.5s 等恢复路径的
    /// 重选先落，只在确有视频轨且 vid 仍丢失时补选（健康时重选会白白
    /// 重建解码链，硬解回退软解有数秒卡顿）。
    private func checkVideoTrackAfterPiPStop() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, let engine else { return }
            let hasVideo = !core.info.videoTracks.isEmpty
            let selected = engine.isVideoTrackSelected
            PiPDebugLog.log("[PiP] post-stop vid check: hasVideo=%d selected=%d",
                            hasVideo, selected)
            guard hasVideo, !selected else { return }
            PiPDebugLog.log("[PiP] vid reselect (self-heal)")
            engine.setVideoEnabled(false)
            engine.setVideoEnabled(true)
        }
    }

    private func releaseAccess() {
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
    }

    // MARK: - 本地文件源（浏览 tab）

    /// 启动时从 UserDefaults 恢复已授权根目录（stale bookmark 由 LocalSource 续期并回存）。
    private func restoreLocalRoots() {
        let bookmarks = UserDefaults.standard.array(forKey: Self.localRootBookmarksKey) as? [Data] ?? []
        var restored: [URL] = []
        var refreshedBookmarks: [Data] = []
        for data in bookmarks {
            guard let url = try? localSource.restoreRoot(from: data) else { continue }
            restored.append(url)
            refreshedBookmarks.append((try? url.bookmarkData()) ?? data)
        }
        localRoots = restored
        UserDefaults.standard.set(refreshedBookmarks, forKey: Self.localRootBookmarksKey)
    }

    /// 授权并登记新的根目录（去重；持久化 bookmark；安全域访问由 LocalSource 持有）。
    func addLocalRoot(_ url: URL) {
        guard !localRoots.contains(url) else { return }
        guard let bookmark = try? url.bookmarkData() else { return }
        do {
            try localSource.restoreRoot(from: bookmark)
        } catch {
            osd.show(L("无法访问该文件夹"), icon: "exclamationmark.triangle")
            return
        }
        localRoots.append(url)
        var bookmarks = UserDefaults.standard.array(forKey: Self.localRootBookmarksKey) as? [Data] ?? []
        bookmarks.append(bookmark)
        UserDefaults.standard.set(bookmarks, forKey: Self.localRootBookmarksKey)
    }

    /// 浏览页"添加文件夹"（§4/§5）：登记根目录后递归扫描其中全部视频文件，
    /// 按名称顺序加入播放列表连播；重复添加同一文件夹时直接播放（授权已持有）。
    func addLocalRootAndPlay(_ url: URL) {
        addLocalRoot(url)
        let videos = localSource.videoURLs(under: url)
        guard !videos.isEmpty else {
            osd.show(L("文件夹内没有视频文件"), icon: "exclamationmark.triangle")
            return
        }
        open(urls: videos)
    }

    /// 移除根目录入口（不删文件；安全域访问随会话结束释放）。
    func removeLocalRoot(_ url: URL) {
        guard let index = localRoots.firstIndex(of: url) else { return }
        localRoots.remove(at: index)
        var bookmarks = UserDefaults.standard.array(forKey: Self.localRootBookmarksKey) as? [Data] ?? []
        if bookmarks.indices.contains(index) {
            bookmarks.remove(at: index)
            UserDefaults.standard.set(bookmarks, forKey: Self.localRootBookmarksKey)
        }
    }

    // MARK: - 断点续播

    private func observeEvents() {
        core.eventBus.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self else { return }
                switch event {
                case .fileLoaded:
                    // 连播进入的非首文件：补登记历史（首文件在 open 时已 record），
                    // 否则后续进度落盘会因查无此条目而丢失。
                    if let url = self.playingURL, url != self.currentURL {
                        self.history.record(url: url, bookmark: nil)
                    }
                    if let position = self.pendingResumePosition {
                        self.pendingResumePosition = nil
                        self.core.seek(to: position)
                        self.osd.show(String(format: L("已从 %@ 继续播放"), Self.formatTime(position)),
                                      icon: "clock.arrow.circlepath")
                    }
                case .endFile(let reason):
                    // 自然播完清除断点（以实际在播项为准），下次从头播放。
                    if reason == EngineEvent.EndReason.eof.rawValue, let url = self.playingURL {
                        self.history.clearProgress(url: url)
                    }
                    // 播放失败提示（§8 错误状态）；UI 停在播放页由用户决定关闭。
                    if reason == EngineEvent.EndReason.error.rawValue {
                        self.osd.show(L("播放失败，无法解码该文件"),
                                      icon: "exclamationmark.triangle", duration: 5)
                    }
                default:
                    break
                }
            }
            .store(in: &cancellables)
    }

    /// 播放期间每 5s 落盘一次进度。
    private func startAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.saveProgress()
            }
        }
    }

    private func saveProgress() {
        guard let url = playingURL, core.info.duration > 0 else { return }
        history.updateProgress(url: url, position: core.info.position, duration: core.info.duration)
    }

    // MARK: - 工具

    static func formatTime(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0 else { return "--:--" }
        let total = Int(time.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
