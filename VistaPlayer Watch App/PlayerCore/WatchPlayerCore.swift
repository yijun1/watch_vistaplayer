//
//  WatchPlayerCore.swift
//  VistaPlayer Watch App
//
//  播放核心：按文件格式分流
//    - AVPlayer（原生支持：mp4 / mov / m4v / mp3 / m4a / aac / wav）
//    - FLACAudioPlayer fallback（FLAC / OGG / Opus / WMA / APE 等系统 AVPlayer 无法播放的音频）
//
//  两个底层播放器对外暴露统一接口：
//    open(file:resumeFrom:) / play() / pause() / togglePause()
//    seek(to:) / seek(by:) / setRate(_:) / stop()
//    @Published state / position / duration / playbackRate / error / isAudioOnly
//

import Foundation 
import AVFoundation
import Combine
import WatchKit

/// 播放状态
enum WatchPlayerState: String {
    case idle
    case loading
    case playing
    case paused
    case seeking
    case ended
    case error
}

/// 当前使用的底层实现
private enum BackendKind {
    case none
    case avPlayer      // 视频 / 原生支持的音频
    case flacFallback  // AVPlayer 不支持的音频
}

/// 播放核心：管理 AVPlayer 状态机
@MainActor
final class WatchPlayerCore: ObservableObject {

    // MARK: - AVPlayer 实例（视频 / 原生音频）

    /// 暴露为 @Published，确保 SwiftUI VideoPlayer 在 player 创建后能重新挂载
    @Published private(set) var avPlayer: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var timeObserver: Any?

    // MARK: - FLAC Fallback（非原生音频）

    private let flacPlayer = FLACAudioPlayer()
    private var flacCancellables = Set<AnyCancellable>()

    // MARK: - 状态

    @Published var state: WatchPlayerState = .idle
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var playbackRate: Double = 1.0
    @Published var error: String?
    /// 当前曲目的内嵌专辑封面（无则 nil，UI 回落到类型图标）
    @Published private(set) var artwork: UIImage?
    /// 当前音频的 LRC 歌词（无同名 .lrc 或视频 → 空数组，UI 不显示歌词入口）
    @Published private(set) var lyrics: [WatchLyricLine] = []
    @Published var isBuffering: Bool = false
    /// 当前 volume（范围 0…1），AVPlayer + FLAC 引擎同步修改
    @Published var volume: Float = 1.0
    /// 是否为纯音频（FLAC / MP3 / M4A 等 → 此时播放页显示音频 UI，不挂 VideoPlayer）
    @Published private(set) var isAudioOnly: Bool = false

    /// FLAC fallback 路由倍速固定 1.0x（AVAudioEngine 变速会破音），UI 据此提示用户
    var isRateLocked: Bool { backend == .flacFallback }

    /// 当前播放的文件
    private(set) var currentFile: WatchMediaFile?

    /// 断点续播恢复位置
    private var pendingSeekPosition: TimeInterval?

    // MARK: - 当前 backend

    private var backend: BackendKind = .none

    // MARK: - KVO 观察者

    private var cancellables = Set<AnyCancellable>()

    // MARK: - Swift 6 Concurrency Bridge (@Sendable 回调访问 MainActor self)

    private struct UncheckedBridge {
        weak var target: WatchPlayerCore?
    }
    private var bridge: UncheckedBridge!

    init() {
        self.bridge = UncheckedBridge(target: nil)
        self.bridge.target = self
    }

    // MARK: - 格式判断

    /// AVPlayer 在 watchOS 上原生支持的扩展名（视频 + 音频）
    private static let avPlayerVideoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "3gp"
    ]
    private static let avPlayerAudioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "m4b"
    ]
    /// 需要走 FLACAudioPlayer fallback 的扩展名
    private static let flacFallbackExtensions: Set<String> = [
        "flac", "ogg", "oga", "opus", "wma", "ape"
    ]

    private static func route(for ext: String) -> BackendKind {
        let e = ext.lowercased()
        if avPlayerVideoExtensions.contains(e) { return .avPlayer }
        if avPlayerAudioExtensions.contains(e) { return .avPlayer }
        if flacFallbackExtensions.contains(e) { return .flacFallback }
        // 未知扩展名 → 先尝试 AVPlayer
        return .avPlayer
    }

    // MARK: - 公共 API

    /// 打开本地文件
    func open(file: WatchMediaFile, resumeFrom: TimeInterval? = nil) {
        // 先清理旧的
        print("🎬 [Player] open BEGIN: \(file.fileName) (resumeFrom=\(String(describing: resumeFrom)))")
        cleanup()
        print("🎬 [Player] cleanup done")

        currentFile = file
        pendingSeekPosition = resumeFrom

        // 异步提取内嵌专辑封面（播放器舞台 + NowPlaying 锁屏共用）
        artwork = nil
        Task {
            let img = await WatchArtworkLoader.load(url: file.url)
            // 防止快速切歌时旧任务覆盖新曲目的封面
            if currentFile?.id == file.id {
                artwork = img
            }
        }

        // 音频文件自动加载同名 .lrc 歌词（无则保持空，UI 不显示歌词入口）
        lyrics = []
        if file.mediaType == .audio {
            Task {
                let lines = WatchLyricsLoader.load(for: file)
                // 防止快速切歌时旧任务覆盖新曲目的歌词
                if currentFile?.id == file.id {
                    lyrics = lines
                }
            }
        }

        let ext = file.url.pathExtension.lowercased()
        let kind = Self.route(for: ext)
        isAudioOnly = file.mediaType == .audio

        print("🎬 [Player] open: \(file.fileName) (type=\(file.mediaType.rawValue), ext=\(ext), backend=\(backendLabel(kind)))")

        // 播放前声明前台音频会话分类（注意：真机不主动 setActive(true)，
        // 由 AVPlayer/AVAudioEngine 在真正起播时内部激活，避免 !cat 561015905）
        activateAudioSession()

        switch kind {
        case .avPlayer:
            openAVPlayer(file: file)
        case .flacFallback:
            openFLAC(file: file)
        case .none:
            state = .error
            error = L("未知播放后端")
        }
        print("🎬 [Player] open END: state=\(state.rawValue)")
    }

    func play() {
        switch backend {
        case .avPlayer:
            guard let player = avPlayer else {
                print("⚠️ [Player] play() skipped — AVPlayer is nil")
                return
            }
            print("▶️ [Player] play() (AVPlayer)")
            player.play()
            state = .playing
        case .flacFallback:
            print("▶️ [Player] play() (FLAC)")
            flacPlayer.playbackRate = playbackRate
            flacPlayer.play()
        case .none:
            print("⚠️ [Player] play() skipped — no backend")
        }
    }

    func pause() {
        switch backend {
        case .avPlayer:
            avPlayer?.pause()
        case .flacFallback:
            flacPlayer.pause()
        case .none: break
        }
        state = .paused
        print("⏸️ [Player] pause()")
    }

    func togglePause() {
        if state == .playing {
            pause()
        } else if state == .paused || state == .ended {
            if state == .ended {
                // 从头开始
                switch backend {
                case .avPlayer:
                    avPlayer?.seek(to: .zero)
                case .flacFallback:
                    flacPlayer.seek(to: 0)
                case .none: break
                }
            }
            play()
        }
    }

    /// 绝对位置 seek
    func seek(to targetTime: TimeInterval) {
        switch backend {
        case .avPlayer:
            guard let player = avPlayer else { return }
            state = .seeking
            let cmTime = CMTime(seconds: targetTime, preferredTimescale: 600)
            // AVPlayer.seek completionHandler 默认是非 @Sendable 非 MainActor 的，
            // Swift 6 需要显式切回 MainActor 去改 state；内层 Task 用独立 [weak self]
            // 捕获，避免捕获外层 weak var 触发并发检查告警。
            player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.state = self.avPlayer?.timeControlStatus == .playing ? .playing : .paused
                }
            }
        case .flacFallback:
            state = .seeking
            flacPlayer.seek(to: targetTime)
            // seek 完成后根据 flacPlayer 状态同步
            switch flacPlayer.state {
            case .playing: state = .playing
            case .paused: state = .paused
            case .ended: state = .ended
            default: break
            }
        case .none: break
        }
    }

    /// 相对位置 seek
    func seek(by delta: TimeInterval) {
        let target = max(0, min(position + delta, duration))
        seek(to: target)
    }

    /// 切换倍速（0.5 ~ 2.0）
    func setRate(_ rate: Double) {
        playbackRate = rate
        switch backend {
        case .avPlayer:
            avPlayer?.rate = Float(rate)
        case .flacFallback:
            flacPlayer.setRate(rate)
        case .none: break
        }
        print("⚡ [Player] rate = \(rate)")
    }

    /// 设置音量（0…1 区间，超范围自动 clamp）
    func setVolume(_ v: Double) {
        let clamped = Float(max(0.0, min(v, 1.0)))
        volume = clamped
        switch backend {
        case .avPlayer:
            avPlayer?.volume = clamped
        case .flacFallback:
            flacPlayer.setVolume(clamped)
        case .none: break
        }
        print("🔊 [Player] volume = \(clamped)")
    }

    func stop() {
        print("⏹️ [Player] stop()")
        cleanup()
        state = .idle
    }

    /// 保存当前位置给断点续播（每 5s 调用一次）
    func savePosition() -> (TimeInterval, TimeInterval)? {
        guard state != .idle, state != .error else { return nil }
        let pos: TimeInterval = {
            switch backend {
            case .avPlayer: return avPlayer?.currentTime().seconds ?? position
            case .flacFallback: return flacPlayer.position
            case .none: return position
            }
        }()
        return (pos, duration)
    }

    /// 获取 AVPlayer 实例（给 SwiftUI VideoPlayer 用）
    func makeSwiftUIPlayer() -> AVPlayer? {
        return avPlayer
    }

    // MARK: - 各 Backend open 实现

    private func openAVPlayer(file: WatchMediaFile) {
        backend = .avPlayer

        let asset = AVURLAsset(url: file.url)
        let item = AVPlayerItem(asset: asset)
        self.playerItem = item

        let player = AVPlayer(playerItem: item)
        self.avPlayer = player

        // 对 watchOS AVPlayer，音量默认值可能受 "Silent Mode" / route 影响，
        // 按当前用户设置的 volume 同步（用户在播放页的音量选择持久生效）
        player.volume = volume
        // rate 这里不先设置 —— readyToPlay 之后再 play() + rate 更稳
        // （如果先设置 rate=1 但 AVPlayerItem.status 还不是 ready，内部可能静音）

        // 绑定 KVO
        bind(item: item, player: player)

        state = .loading

        // 异步加载 duration + 可播放性
        Task {
            let d = try? await asset.load(.duration)
            duration = d?.seconds ?? 0
            print("ℹ️ [Player] duration loaded: \(duration) s")
        }
    }

    private func openFLAC(file: WatchMediaFile) {
        backend = .flacFallback

        // 订阅 flacPlayer 的 @Published → 同步到本对象
        flacCancellables.removeAll()

        flacPlayer.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] s in
                guard let self = self else { return }
                switch s {
                case .idle: break
                case .loading: self.state = .loading
                case .playing: self.state = .playing
                case .paused:  self.state = .paused
                case .ended:   self.state = .ended
                case .error:   self.state = .error
                }
            }
            .store(in: &flacCancellables)

        flacPlayer.$position
            .receive(on: RunLoop.main)
            .sink { [weak self] p in
                self?.position = p
            }
            .store(in: &flacCancellables)

        flacPlayer.$duration
            .receive(on: RunLoop.main)
            .sink { [weak self] d in
                self?.duration = d
            }
            .store(in: &flacCancellables)

        flacPlayer.$error
            .receive(on: RunLoop.main)
            .sink { [weak self] e in
                self?.error = e
            }
            .store(in: &flacCancellables)

        // flacPlayer.open() 是同步完成的（AVAudioFile 打开文件耗时很短）
        state = .loading
        flacPlayer.open(url: file.url)

        // 如果有断点恢复位，且状态正常 → seek
        if let resume = pendingSeekPosition, resume > 0, flacPlayer.state != .error {
            flacPlayer.seek(to: resume)
            pendingSeekPosition = nil
        }

        // 点击即播：open 成功后直接起播（open 内部停在 .paused）
        if flacPlayer.state != .error {
            play()
        }
    }

    // MARK: - AVAudioSession

    /// 为启动播放做准备：设置 category，但不要手动 `setActive(true)`。
    /// 真机上如果预先 setActive，AVPlayer.play() / AVAudioEngine.start() 再激活时
    /// 会导致 AURemoteIO 初始化报错 !cat (561015905)。session 的真正激活
    /// 由播放管线（AVPlayer 开始渲染/engine start）内部完成。
    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()

        let attempts: [() throws -> Void] = [
            { try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: []) },
            { try session.setCategory(.playback, mode: .default, options: []) },
        ]
        var ok = false
        for tryIt in attempts {
            do {
                try tryIt()
                ok = true
                break
            } catch {
                print("⚠️ [Player] setCategory attempt: \(error.localizedDescription)")
            }
        }
        if ok {
            print("🔊 [Player] AVAudioSession: category=\(session.category.rawValue) (did NOT pre-setActive, waiting for engine/player)")
        } else {
            print("❌ [Player] AVAudioSession: all setCategory attempts failed; still proceeding to play()")
        }

        // watchOS 上没有 AVAudioSession.overrideOutputAudioPort（.speaker/.none 都不可用），
        // 由系统决定路由。如果是模拟器，声音可能走 Mac 扬声器，手动调节系统音量即可。
        let route = session.currentRoute
        let outputs = route.outputs.map { "\($0.portType.rawValue)[\($0.portName)]" }.joined(separator: ",")
        let inputs = route.inputs.map { $0.portType.rawValue }.joined(separator: ",")
        print("🔊 [Player] currentRoute: outputs=[\(outputs)], inputs=[\(inputs)]")
        print("🔊 [Player] outputVolume=\(session.outputVolume)")
    }

    // MARK: - AVPlayer Bind (KVO / Notifications)

    private func bind(item: AVPlayerItem, player: AVPlayer) {
        // 播放状态观察
        item.publisher(for: \.status)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak player] status in
                Task { @MainActor in
                    guard let self = self else { return }
                    switch status {
                    case .readyToPlay:
                        print("✅ [Player] AVPlayerItem readyToPlay — calling play() + rate=\(self.playbackRate)")
                        self.state = .playing
                        // 点击即播：无论有无断点都先起播
                        player?.play()
                        player?.rate = Float(self.playbackRate)
                        // 断点恢复（seek completion 会把 state 修正回 playing）
                        if let resume = self.pendingSeekPosition, resume > 0 {
                            self.seek(to: resume)
                            self.pendingSeekPosition = nil
                        } else {
                            // 二次检查：0.5 秒后如果 player 还没 play（timeControlStatus==paused），再触发一次
                            Task { [weak self, weak player] in
                                try? await Task.sleep(nanoseconds: 500_000_000)
                                Task { @MainActor in
                                    guard let self = self, let p = player else { return }
                                    if p.timeControlStatus != .playing, self.state == .playing {
                                        print("🔄 [Player] timeControlStatus not playing — retry play()")
                                        p.play()
                                        p.rate = Float(self.playbackRate)
                                    }
                                    print("ℹ️ [Player] timeControlStatus=\(p.timeControlStatus.rawValue), volume=\(p.volume)")
                                }
                            }
                        }
                    case .failed:
                        let err = item.error?.localizedDescription ?? "Unknown error"
                        let under = (item.error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError
                        print("❌ [Player] AVPlayerItem failed: \(err) underlying=\(String(describing: under))")
                        self.state = .error
                        self.error = err
                    case .unknown:
                        print("ℹ️ [Player] AVPlayerItem status = unknown")
                    @unknown default:
                        break
                    }
                }
            }
            .store(in: &cancellables)

        // timeControlStatus 观察（诊断是否真的在播放）
        player.publisher(for: \.timeControlStatus)
            .receive(on: RunLoop.main)
            .sink { status in
                let label: String
                switch status {
                case .paused: label = "paused"
                case .waitingToPlayAtSpecifiedRate: label = "waiting"
                case .playing: label = "playing"
                @unknown default: label = "unknown(\(status.rawValue))"
                }
                print("ℹ️ [Player] timeControlStatus → \(label)")
            }
            .store(in: &cancellables)

        // reasonForWaitingToPlay（诊断）
        if #available(watchOS 10.0, *) {
            player.publisher(for: \.reasonForWaitingToPlay)
                .receive(on: RunLoop.main)
                .sink { reason in
                    if let r = reason {
                        print("⏳ [Player] waiting reason: \(r.rawValue)")
                    }
                }
                .store(in: &cancellables)
        }

        // 缓冲状态观察
        item.publisher(for: \.isPlaybackBufferEmpty)
            .receive(on: RunLoop.main)
            .sink { [weak self] empty in
                self?.isBuffering = empty
            }
            .store(in: &cancellables)

        // 播放结束
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                print("🏁 [Player] playback ended (AVPlayer)")
                Task { @MainActor in
                    self?.state = .ended
                }
            }
            .store(in: &cancellables)

        // 定期更新 position
        // addPeriodicTimeObserver 的 block 默认是 @Sendable，不能直接捕获 MainActor self；
        // 用 UncheckedBridge 弱引用回跳。
        guard let bridgeRef = bridge else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
                bridgeRef.target?.position = time.seconds
            }
        }
    }

    // MARK: - Cleanup

    private func cleanup() {
        // AVPlayer 侧
        if let observer = timeObserver {
            avPlayer?.removeTimeObserver(observer)
            timeObserver = nil
        }
        avPlayer?.pause()
        avPlayer = nil
        playerItem = nil
        cancellables.removeAll()

        // FLAC 侧
        flacCancellables.removeAll()
        flacPlayer.close()

        backend = .none
        isAudioOnly = false
        position = 0
        duration = 0
        isBuffering = false
        error = nil
        artwork = nil
        lyrics = []
    }

    // MARK: - Helpers (日志)

    private func backendLabel(_ k: BackendKind) -> String {
        switch k {
        case .none: return "none"
        case .avPlayer: return "AVPlayer"
        case .flacFallback: return "FLACAudioPlayer"
        }
    }

    nonisolated deinit {
        Task { @MainActor [weak self] in
            self?.cleanup()
        }
    }
}
