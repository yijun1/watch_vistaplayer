//
//  VistaPlayerApp.swift
//  VistaPlayer Watch App
//
//  Apple Watch 本地视频播放器 —— Mac HTTP Server → Watch URLSession Client 架构
//

import SwiftUI
import WatchKit
import Combine

@main
struct VistaPlayer_Watch_AppApp: App {
    @StateObject private var appModel = WatchAppModel()
    // —— 注意：不要用 isPresented + 独立 @State selectedFile！
    //    SwiftUI 的 fullScreenCover(isPresented:) 在内容闭包里"异步地"读取 @State 时，
    //    经常拿到旧快照（尤其是第一次赋值 → sheet onAppear 之间的同一个 RunLoop 里），
    //    导致 if let file = selectedFile 判空 -> 显示"没有选择文件"。
    //    改用 fullScreenCover(item:) 由 SwiftUI 原子地把 item 作为 Binding 传入，
    //    destination 构造时机一定是 item 非 nil 的新快照。

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(appModel)
                .environmentObject(appModel.settings)
                .environmentObject(appModel.downloader)
                .environmentObject(appModel.playlist)
                // 首页要实时观察播放进度（position 每 0.5s 刷新），player 必须独立注入
                .environmentObject(appModel.player)
                // —— 界面语言：locale 驱动格式化，layoutDirection 驱动 RTL（ar/he/ur），
                //    .id 驱动切换语言后整棵视图树重建（L() 查表即时生效的前提）
                .environment(\.locale, appModel.settings.appLanguage.locale ?? .autoupdatingCurrent)
                .environment(\.layoutDirection, appModel.settings.appLanguage.layoutDirection)
                .id(appModel.settings.appLanguage)
                // —— item: Binding<WatchMediaFile?> → 当 appModel.selectedPlayFile
                //    从 nil → 非 nil，SwiftUI 会立刻以"那个非 nil 值"为参数构建 destination。
                //    同 onChange 先设值再 fullScreenCover 的竞争 100% 消除。
                .fullScreenCover(
                    item: Binding(
                        get: { appModel.selectedPlayFile },
                        set: { appModel.selectedPlayFile = $0 }
                    )
                ) { file in
                    // 这个闭包接收的 file 是当次弹出的"确定非 nil"的 WatchMediaFile，
                    // 不需要 if let，也不会和 onChange 的 @State 快照不同步。
                    // —— NavigationStack + 隐藏 navigationBar：watchOS 26 会给 fullScreenCover
                    //    自动叠加系统级圆形 ✕ 关闭按钮（top-leading），与 App 自绘的返回/
                    //    退出按钮重复；包一层 NavigationStack 并隐藏 navigationBar 可去掉它，
                    //    关闭交互由播放页自己的返回按钮承担。
                    NavigationStack {
                        WatchPlayerView(file: file)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                        .environmentObject(appModel)
                        .environmentObject(appModel.settings)
                        .environmentObject(appModel.downloader)
                        .environmentObject(appModel.playlist)
                        .environmentObject(appModel.player)
                        .onAppear {
                            print("🔄 [App] fullScreenCover(item:) sheet onAppear — file=\(file.fileName), id=\(file.id)")
                        }
                        .onDisappear {
                            print("🔄 [App] fullScreenCover(item:) sheet onDisappear")
                            // 关闭时清理：下一次点同文件能再次触发 item 变化
                            if appModel.selectedPlayFile?.id == file.id {
                                appModel.selectedPlayFile = nil
                            }
                        }
                }
                .onChange(of: appModel.selectedPlayFile) { _, newFile in
                    if let f = newFile {
                        print("🔄 [App] selectedPlayFile 非 nil: \(f.fileName) (id=\(f.id)). fullScreenCover(item:) 会自动弹出。")
                    } else {
                        print("🔄 [App] selectedPlayFile 变为 nil — fullScreenCover(item:) 自动关闭")
                    }
                }
        }
    }
}

/// App 层装配：管理全局单例和生命周期
@MainActor
final class WatchAppModel: ObservableObject {
    
    // MARK: - 核心管理器
    
    /// 本地文件存储管理
    let storage = WatchStorageManager()

    /// 文件完整性校验器
    let integrityChecker = WatchIntegrityChecker()

    /// HTTP 下载管理（从 Mac Server 下载）
    let downloader = WatchFileDownloadManager()

    /// 播放核心（AVPlayer 封装）
    let player = WatchPlayerCore()

    /// 历史记录
    let history = WatchHistoryStore()

    /// App 设置
    let settings = WatchAppSettings()

    /// AVAudioSession 管理（后台音频 + 中断处理）
    let audioSession = WatchAudioSessionManager()

    /// NowPlaying 控制中心
    lazy var nowPlaying = WatchNowPlayingController(player: player)

    /// 播放队列（库视图 + 播放器 ⏮/⏭ 切歌 共享数据源）
    let playlist = WatchPlaylistStore()
    
    // MARK: - 状态

    /// 用户点击文件 → 请求播放
    @Published var selectedPlayFile: WatchMediaFile?

    /// 已下载的本地文件列表
    @Published var localFiles: [WatchMediaFile] = []

    /// fileID → 完整性报告（刷新列表后同步重新计算）
    @Published var integrityReports: [String: WatchFileIntegrityReport] = [:]

    /// 当前是否有损坏文件（用于 UI 顶部横幅）
    @Published var hasCorruptedFiles: Bool = false

    /// Mac Server 连接状态
    @Published var serverURL: URL?
    
    // MARK: - 初始化
    
    init() {
        // 恢复用户上次选择的界面语言（运行期查表重定向，须在首次渲染前完成）
        WatchLocalization.apply(settings.appLanguage)

        // 先恢复用户配置的 Mac Server 地址
        serverURL = settings.macServerURL

        // 刷新本地文件列表（在 playlist.attach 之前做，保证 $localFiles 订阅首次有值）
        refreshLocalFiles()

        // 下载完成后刷新本地文件列表
        downloader.onTaskCompleted = { [weak self] _ in
            Task { @MainActor in self?.refreshLocalFiles() }
        }

        // —— 关键：playlist 要在 MainActor 里 attach（store 本身是 @MainActor）
        // playlist 会订阅 appModel.$localFiles / settings，下载完成 → refreshLocalFiles
        // 后自动重排 orderedFiles，让播放列表始终同步。
        Task { @MainActor in playlist.attach(appModel: self) }

        // NowPlaying 切歌命令 → 播放队列
        nowPlaying.onNextTrack = { [weak self] in self?.playNext() }
        nowPlaying.onPreviousTrack = { [weak self] in self?.playPrevious() }

        // —— 关键：把 settings 的变更转发为 appModel 的 objectWillChange。
        //    App body 只观察 appModel（@StateObject），settings（let 属性）自己的
        //    @Published 变化不会触发 App body 重算，.id(settings.appLanguage) 就不
        //    会刷新、整树不重建，表现为「切语言不立即生效」。转发后 App body 重算，
        //    .id 变化 → 整树按新语言重建（apply 已在 appLanguage.didSet 完成）。
        settings.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
        
        // 激活后台音频会话（如果用户启用）
        if settings.backgroundAudioEnabled {
            audioSession.activateBackgroundAudio()
        }
        
        // 监听中断通知 → 联动播放器
        // NotificationCenter.addObserver 的 block 是非 @Sendable / 非隔离，
        // 在 Swift 6 下不能直接调用 @MainActor 的 player.play()/pause()，
        // 所以全部用 Task { @MainActor in ... } 包裹。
        Task { @MainActor in
            // 监听播放器状态变化，同步 NowPlaying
            NotificationCenter.default.addObserver(
                forName: .vistaPlayerInterruptionBegan,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.player.pause()
                }
            }
            NotificationCenter.default.addObserver(
                forName: .vistaPlayerInterruptionEnded,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.player.play()
                }
            }
            NotificationCenter.default.addObserver(
                forName: .vistaPlayerRouteDisconnected,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.player.pause()
                }
            }

            // 播完自动连播（AVPlayer / FLAC 两条路由都会上报 .ended）
            self.player.$state
                .filter { $0 == .ended }
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.handlePlaybackEnded() }
                }
                .store(in: &self.cancellables)

            // 「后台音频」开关联动：关闭时立即停用音频会话（后台播放随之停止）
            self.settings.$backgroundAudioEnabled
                .dropFirst()
                .sink { [weak self] enabled in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if enabled {
                            self.audioSession.activateBackgroundAudio()
                        } else {
                            self.audioSession.deactivate()
                        }
                    }
                }
                .store(in: &self.cancellables)
        }
    }
    
    // MARK: - 公共 API

    func refreshLocalFiles() {
        localFiles = storage.listFiles()
        print("📂 [Storage] 本地文件数: \(localFiles.count)")
        for f in localFiles {
            print("   - \(f.fileName) (\(f.mediaType.rawValue), \(f.formattedSize))")
        }
        refreshIntegrityReports()
    }

    /// 重新计算完整性报告
    func refreshIntegrityReports() {
        let reports = integrityChecker.verifyAll(files: localFiles)
        integrityReports = reports
        hasCorruptedFiles = reports.values.contains { $0.status == .corrupted }
    }

    func integrity(of file: WatchMediaFile) -> WatchFileIntegrityReport? {
        integrityReports[file.id]
    }

    func play(_ file: WatchMediaFile) {
        print("🎯 [App] play() called: \(file.fileName), id=\(file.id), integrity=\(integrity(of: file)?.shortLabel ?? "nil")")
        // 损坏文件：先弹报告并阻断起播（防止播放器崩溃/静默失败）
        if let report = integrity(of: file), report.status == .corrupted {
            print("🚫 [App] 拒绝播放损坏文件: \(file.fileName) — \(report.reason ?? "未知")")
            errorMessage = String(format: L("文件已损坏：%@"), report.reason ?? L("请在本地列表中删除后重新下载。"))
            return
        }

        // 进入播放器前先把 playlist 对齐到该文件（用户可在播放器里切 ⏮⏭）。
        // 根据文件类型自动过滤：视频文件 → 视频队列；音频 → 音频队列；fallback 全库
        let filter: WatchPlaylistStore.Filter
        switch file.mediaType {
        case .audio: filter = .audio
        case .video: filter = .video
        default:      filter = .all
        }
        Task { @MainActor in
            playlist.beginPlayback(from: file, filter: filter)
        }

        // 若当前文件已在播放中（例如用户第二次点同一行），先显式 nil → 再赋值，
        // 保证 onChange 触发 & sheet 重新 init（否则 id 相同，SwiftUI 可能不重建）。
        if selectedPlayFile?.id == file.id {
            print("🎯 [App] 同文件再次点击 -> reset selectedPlayFile 触发 sheet 重建")
            selectedPlayFile = nil
            DispatchQueue.main.async { [weak self] in
                self?.selectedPlayFile = file
            }
        } else {
            selectedPlayFile = file
        }
        print("🎯 [App] play() end: selectedPlayFile.id=\(selectedPlayFile?.id ?? "nil")")
    }

    func delete(_ file: WatchMediaFile) {
        storage.deleteFile(file)
        history.remove(id: file.id)
        refreshLocalFiles()
    }

    /// 重命名文件：存储层改名（含 manifest 迁移）→ 历史记录按新 id 迁移 → 刷新列表
    func rename(_ file: WatchMediaFile, toNewStem stem: String) {
        guard let newURL = storage.renameFile(file, toNewStem: stem) else {
            errorMessage = L("重命名失败：名称为空或已存在同名文件")
            return
        }
        // 名称没变（无操作）→ 不碰历史
        guard newURL.path != file.filePath else { return }
        let oldID = file.id
        let oldEntry = history.entry(for: file)
        refreshLocalFiles()
        // 文件 id = SHA256(路径+大小+mtime)，改名后 id 变化；
        // 把历史记录（断点/播放时间）迁移到新 id，避免改名后丢失「继续播放」
        if let newFile = localFiles.first(where: { $0.filePath == newURL.path }) {
            if let e = oldEntry {
                history.upsert(WatchHistoryEntry(
                    id: newFile.id,
                    fileName: newFile.fileName,
                    filePath: newFile.filePath,
                    position: e.position,
                    duration: e.duration,
                    lastPlayedAt: e.lastPlayedAt
                ))
            }
            history.remove(id: oldID)
        }
    }

    /// 顶层错误消息（供 UI toast 显示）
    @Published var errorMessage: String? = nil

    /// Combine 订阅（自动连播等）
    private var cancellables = Set<AnyCancellable>()

    // MARK: - 播放列表切歌（⏮⏭ / NowPlaying / 播完连播 共用入口）

    /// ⏭ 下一首。返回 nil（loop=off 到队尾）时停在当前不动。
    func playNext() {
        guard let next = playlist.advanceToNext(reason: "user") else {
            print("📚 [App] playNext: 队列已到末尾（loop=off），停止")
            return
        }
        switchToTrack(next)
    }

    /// ⏮ 上一首。
    func playPrevious() {
        guard let prev = playlist.retreatToPrev() else { return }
        switchToTrack(prev)
    }

    /// 上一次处理 .ended 的时间 & 连续「秒切」计数（连播熔断用）
    private var lastEndedHandledAt: Date = .distantPast
    private var consecutiveFastEnds = 0

    /// 播完自动连播：与 ⏭ 完全同一条路径，连播策略由 playlist 内
    /// settings.shuffleEnabled / loopMode 决策。
    private func handlePlaybackEnded() {
        // —— 熔断：相邻两次 ended 间隔 < 3s 视为「秒切」（起播即结束），
        //    连续 3 次则停止连播，防止异常文件在 loop.all 环绕下无限跳过（死循环兜底）。
        let now = Date()
        consecutiveFastEnds = (now.timeIntervalSince(lastEndedHandledAt) < 3) ? consecutiveFastEnds + 1 : 0
        lastEndedHandledAt = now
        guard consecutiveFastEnds < 3 else {
            print("🛑 [App] 连播熔断：连续 \(consecutiveFastEnds) 首秒切，停止自动连播")
            consecutiveFastEnds = 0
            errorMessage = L("多首文件连续播放失败，已停止自动连播")
            return
        }
        print("📚 [App] 播放结束 → 自动连播")
        // —— 断点清零：自然播完的文件，下次点播 / 列表循环环绕回来时从头再播，
        //    而不是 resume 到结尾导致起播即 ended（死循环真因）。
        if let cur = player.currentFile, player.duration > 0 {
            history.record(file: cur, position: 0, duration: player.duration)
        }
        playNext()
    }

    /// 切到队列中的指定文件：
    /// - 同一文件（单曲循环）→ 就地 seek(0) 重播，不重建 sheet
    /// - 损坏文件 → 阻断并提示（与 play() 同一保护语义）
    /// - 播放页在前台 → 复用「nil → 异步赋值」模式触发 fullScreenCover(item:) 换曲
    /// - 播放页已关闭（后台锁屏听音）→ 保存旧进度后直接换流，不弹 UI
    private func switchToTrack(_ file: WatchMediaFile) {
        if file.id == selectedPlayFile?.id {
            player.seek(to: 0)
            player.play()
            return
        }
        if let report = integrity(of: file), report.status == .corrupted {
            print("🚫 [App] 切歌目标已损坏，阻断: \(file.fileName)")
            errorMessage = String(format: L("文件已损坏：%@"), file.fileName)
            return
        }
        print("📚 [App] 切歌 → \(file.fileName)")
        if selectedPlayFile != nil {
            // 播放页在前台：nil → 异步赋值 触发 fullScreenCover(item:) 换曲重建
            selectedPlayFile = nil
            DispatchQueue.main.async { [weak self] in
                self?.selectedPlayFile = file
            }
        } else {
            // 后台连续播放（锁屏/垂腕）：保存旧进度后直接换流，不弹 UI；
            // 连播的新曲目从头开始（resumeFrom: 0），不套用旧断点。
            // 若旧曲目是自然播完（.ended），断点已在 handlePlaybackEnded 清零，
            // 这里跳过保存，避免把结尾位置重新写回历史。
            if player.state != .ended,
               let cur = player.currentFile, let (pos, dur) = player.savePosition() {
                history.record(file: cur, position: pos, duration: dur)
            }
            player.open(file: file, resumeFrom: 0)
        }
    }
}
