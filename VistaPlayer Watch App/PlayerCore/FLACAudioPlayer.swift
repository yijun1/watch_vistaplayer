//
//  FLACAudioPlayer.swift
//  VistaPlayer Watch App
//
//  AVPlayer 在 watchOS 上不支持 FLAC / OGG / Opus / APE 等格式。
//  此类使用 AVAudioEngine + AVAudioFile 的音频解码器（File → PCM）作为 fallback，
//  支持进度查询、seek、暂停/继续。
//
//  watchOS 限制（本文件做了降级）：
//    - AVAudioPlayerNode.rate 不可用
//    - AVAudioUnitTimePitch / AVAudioUnitVarispeed 不可用
//    → 倍速功能在 FLAC fallback 上固定为 1.0（不生效但不会崩溃），UI 仍可切换，显示警告
//    - scheduleBuffer 使用 completionCallbackType: 标签（而不是 iOS 上的 completionType:）
//    - Swift 6 concurrency：Timer / scheduleBuffer 回调中的 @MainActor self 访问
//      通过 withUnsafeCurrentTask 或 Unchecked 存储桥接（下方使用了静态引用池的方式规避）
//

import Foundation
import AVFoundation
import Combine
import WatchKit

/// FLAC 等 AVPlayer 不支持的音频格式的后备播放器
@MainActor
final class FLACAudioPlayer: ObservableObject {

    // MARK: - 状态

    enum State: String {
        case idle
        case loading
        case playing
        case paused
        case ended
        case error
    }

    @Published var state: State = .idle
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var playbackRate: Double = 1.0
    @Published var volume: Float = 1.0
    @Published var error: String?

    // MARK: - 引擎 & 文件

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()

    private var audioFile: AVAudioFile?

    private var sampleRate: Double = 44100.0
    private var totalFrames: AVAudioFrameCount = 0
    private var channels: UInt32 = 2

    /// 已经确认渲染完毕的帧偏移（每次 schedule completion +buffer.frameLength 累加）。
    /// .dataRendered completion 即"该 chunk 已播完"，所以 renderedFrames 本身就是
    /// 准确的播放进度，只是按 0.25s chunk 量化；间隙用墙钟插值（见 updatePosition）。
    private var renderedFrames: AVAudioFramePosition = 0

    /// renderedFrames 最近一次变化（或 play/seek）时的单调墙钟（systemUptime）。
    /// updatePosition 在 playing 态用 base + (now - progressAnchorWall) 插值。
    private var progressAnchorWall: TimeInterval = 0

    /// 时间轴代数：seek / ended 重播时 +1。completion 闭包捕获当时的代数，
    /// 旧代数的 completion 触发时只减 inFlight，不累加 renderedFrames、不补 chunk、
    /// 不置 ended —— 否则 seek 前在飞的旧 chunk 回调会污染新时间轴的进度。
    /// （历史教训：曾用 playerNode.playerTime 算进度，seek 后其 sampleTime 不归零
    ///  且与 renderedFrames 计量重叠，先后造成 2 倍速和 seek 后飙到结尾两个 bug）
    private var timelineGen: Int = 0

    /// 每次调度的帧数 ≈ 0.25s（watch 端内存少，chunk 小一点响应更快）
    private let chunkFrames: AVAudioFrameCount = 11025

    /// 同时保存在队列里的 chunk 数量（保证 ~0.75s 缓冲避免断流）
    private let inFlightTarget = 3

    /// 记录当前在队列中的未完成 chunk 数（防止重复预调度）
    private var inFlight = 0

    /// 定时轮询 position
    private var pollTimer: Timer?

    /// 并发回调桥接：completion / Timer 回调不能直接 @MainActor 捕获 self
    /// 使用非隔离的引用记录 + MainActor 强制 hop 保证线程安全。
    private struct UncheckedBridge {
        weak var target: FLACAudioPlayer?
    }
    private var bridge: UncheckedBridge!

    // MARK: - 初始化

    init() {
        self.bridge = UncheckedBridge(target: nil)
        // self 已在 init 末尾构造好，安全回填
        self.bridge.target = self
    }

    // MARK: - Public

    /// 打开文件
    func open(url: URL) {
        close()

        state = .loading
        position = 0
        renderedFrames = 0
        progressAnchorWall = ProcessInfo.processInfo.systemUptime
        timelineGen += 1
        inFlight = 0

        do {
            // AVAudioFile 默认 commonFormat = processingFormat 即可（FLAC → PCM Float32）
            let file = try AVAudioFile(forReading: url)
            self.audioFile = file

            let format = file.processingFormat
            self.sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100.0
            self.channels = format.channelCount > 0 ? format.channelCount : 2

            let length = file.length
            self.totalFrames = AVAudioFrameCount(length > 0 ? length : 0)
            self.duration = sampleRate > 0 ? Double(totalFrames) / sampleRate : 0

            // —— 真机关键：engine.start() 之前必须设置好 AVAudioSession category
            // 不要提前 setActive(true)，否则在 watchOS 真机上会导致 AUAudioUnit 初始化报错 !cat (561015905)
            // engine.start() 会在内部激活 session；我们只负责 category/mode 配对。
            try Self.configureAudioSessionForEngine()

            // engine 图：playerNode → mainMixerNode → outputNode
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)

            // 主 mixer 初始音量取当前 volume
            engine.mainMixerNode.outputVolume = volume

            // prepare + start 顺序不能颠倒
            engine.prepare()
            do {
                try engine.start()
            } catch let ns as NSError {
                // 真机 561015905 通常是 category 没设置正确或 session 被其他激活占用
                // 再尝试一次：先强行 setCategory(.playback)，不 setActive，再 start
                print("⚠️ [FLAC] engine.start first try: code=\(ns.code) domain=\(ns.domain). Retrying w/ explicit session setup")
                try Self.configureAudioSessionForEngine(force: true)
                engine.prepare()
                try engine.start()
            }

            let codec = "sr=\(Int(sampleRate))Hz, ch=\(channels)"
            print("🎼 [FLAC] open OK: \(codec), duration=\(String(format: "%.2f", duration))s, frames=\(totalFrames)")
            state = .paused
        } catch {
            let msg = String(format: L("无法解码（FLAC fallback）: %@"), error.localizedDescription)
            print("❌ [FLAC] \(msg)")
            self.error = msg
            state = .error
        }
    }

    /// 为 AVAudioEngine 在真机上配置会话。
    /// 注意：watchOS 真机不要手动 `setActive(true)`，`engine.start()`/`AVPlayer.play()` 会在内部激活。
    /// 如果 category 不匹配或先 setActive → AURemoteIO Initialize 失败 !cat 561015905
    private static func configureAudioSessionForEngine(force: Bool = false) throws {
        let session = AVAudioSession.sharedInstance()
        var setCategorySucceeded = false

        // watchOS 支持的 category 组合：按"最宽松 → 推荐"顺序尝试
        let policyAttempts: [() throws -> Void] = [
            // 1. 推荐：播放 + longFormAudio policy（watchOS 7+）
            { try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: []) },
            // 2. 最简：无 policy
            { try session.setCategory(.playback, mode: .default, options: []) },
        ]

        for attempt in policyAttempts {
            do {
                try attempt()
                setCategorySucceeded = true
                break
            } catch {
                print("ℹ️ [FLAC] configureAudioSession attempt failed: \(error.localizedDescription)")
            }
        }

        // 关键：真机上不要 setActive(true)！让 engine.start() / AVPlayer.play() 内部激活。
        // 如果传入 force=true（在第一次 start 失败后兜底），先把当前活跃 session 释放再重设。
        if force {
            do {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                print("ℹ️ [FLAC] force-deactivate (benign): \(error.localizedDescription)")
            }
            // 再设一次 category
            for attempt in policyAttempts {
                do {
                    try attempt()
                    setCategorySucceeded = true
                    break
                } catch { /* continue */ }
            }
        }

        print("🔊 [FLAC] AVAudioSession configured: category=\(session.category.rawValue), setCategoryOK=\(setCategorySucceeded)")
        let outputs = session.currentRoute.outputs.map { "\($0.portType.rawValue)[\($0.portName)]" }.joined(separator: ",")
        print("🔊 [FLAC] currentRoute outputs=[\(outputs)]")

        if !setCategorySucceeded {
            // 分类设置失败，但仍让 engine.start() 再试一次（内部也许能兜底）
            throw NSError(domain: "VistaPlayer.FLAC", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: L("无法配置 AVAudioSession category 为 playback")])
        }
    }

    /// 从当前位置开始播放
    func play() {
        guard state == .paused || state == .ended || state == .loading else { return }
        guard let file = audioFile else { return }

        if state == .ended {
            // 从头开始：清空队列残留，开启新一代时间轴
            playerNode.stop()
            renderedFrames = 0
            timelineGen += 1
            file.framePosition = 0
        }

        // 启动/确保引擎在跑
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch {
                print("⚠️ [FLAC] engine.start failed: \(error)")
            }
        }

        // 先把队列填满（inFlightTarget 个 chunk），保证一启动就有音频数据
        while inFlight < inFlightTarget {
            if !enqueueOneChunk(file: file) { break }
        }

        playerNode.play()
        state = .playing
        progressAnchorWall = ProcessInfo.processInfo.systemUptime
        startPolling()

        print("▶️ [FLAC] play() @ frame \(renderedFrames), inFlight=\(inFlight), rate=\(playbackRate)")
    }

    /// 暂停
    func pause() {
        guard state == .playing else { return }
        // 先冻结进度到当前精确值（pause 后轮询停止，插值不再刷新）
        updatePosition()
        playerNode.pause()
        stopPolling()
        state = .paused
        print("⏸️ [FLAC] pause() @ \(String(format: "%.2f", position))s")
    }

    /// 切换暂停
    func togglePause() {
        if state == .playing { pause() }
        else if state == .paused || state == .ended { play() }
    }

    /// 绝对位置 seek
    func seek(to seconds: TimeInterval) {
        guard let file = audioFile, sampleRate > 0 else { return }

        let clamped = max(0, min(seconds, duration))
        let targetFrame = AVAudioFramePosition(clamped * sampleRate)

        print("🔎 [FLAC] seek \(String(format: "%.2f", position))s → \(String(format: "%.2f", clamped))s (frame \(targetFrame))")

        let wasPlaying = (state == .playing)

        // 丢弃队列中尚未播放的 chunk（否则会先播旧数据再跳到新位置）。
        // 同时开启新一代时间轴：旧代数 chunk 的 completion 之后触发时会被忽略。
        playerNode.stop()
        inFlight = 0
        timelineGen += 1
        renderedFrames = targetFrame
        progressAnchorWall = ProcessInfo.processInfo.systemUptime
        file.framePosition = targetFrame
        position = clamped

        if wasPlaying {
            // 重新填满队列再 play
            while inFlight < inFlightTarget {
                if !enqueueOneChunk(file: file) { break }
            }
            playerNode.play()
            state = .playing
        } else {
            state = .paused
        }
    }

    /// 相对位置 seek
    func seek(by delta: TimeInterval) {
        seek(to: max(0, min(position + delta, duration)))
    }

    /// 倍速（watchOS 上 AVAudioPlayerNode.rate / AVAudioUnitTimePitch 均不可用，降级为只保存值）
    func setRate(_ rate: Double) {
        playbackRate = rate
        print("⚡ [FLAC] rate=\(rate) (watchOS FLAC fallback 倍速暂未生效：节点不可用)")
    }

    /// 音量（0…1，通过 mainMixerNode.outputVolume 控制）
    func setVolume(_ v: Float) {
        let clamped = max(0, min(v, 1.0))
        volume = clamped
        if engine.isRunning {
            engine.mainMixerNode.outputVolume = clamped
        }
    }

    /// 关闭并释放资源
    func close() {
        stopPolling()
        // 防御性 stop/detach：engine/playerNode 可能尚未启动或已被 detach
        do {
            playerNode.stop()
        }
        if engine.isRunning {
            do {
                engine.stop()
            }
        }
        do {
            if engine.attachedNodes.contains(playerNode) {
                engine.detach(playerNode)
            }
        }
        audioFile = nil
        sampleRate = 44100
        totalFrames = 0
        channels = 2
        renderedFrames = 0
        timelineGen += 1
        inFlight = 0
        position = 0
        duration = 0
        error = nil
        state = .idle
        print("⏹️ [FLAC] close()")
    }

    // MARK: - Schedule（单路推进：完成一个 → 补一个）

    /// 从当前 file.framePosition 读一个 chunk 并 enqueue，成功返回 true；EOF/error 返回 false
    @discardableResult
    private func enqueueOneChunk(file: AVAudioFile) -> Bool {
        let currentPos = file.framePosition
        let framesLeft = AVAudioFramePosition(totalFrames) - currentPos
        guard framesLeft > 0 else {
            // EOF —— 等最后一个 chunk 的 completion 再 state = ended
            return false
        }

        let frameCount = AVAudioFrameCount(min(framesLeft, Int64(chunkFrames)))
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: frameCount
              ) else {
            print("⚠️ [FLAC] alloc PCMBuffer failed: frames=\(frameCount)")
            return false
        }

        do {
            try file.read(into: buffer)
        } catch {
            print("⚠️ [FLAC] read buffer failed: \(error)")
            return false
        }

        let actualFrames = buffer.frameLength
        guard actualFrames > 0 else { return false }

        let isLast = file.framePosition >= AVAudioFramePosition(totalFrames)

        inFlight += 1

        // watchOS: scheduleBuffer 参数标签是 completionCallbackType:
        // Swift 6: completion 闭包不能直接捕获 MainActor-isolated self，
        // 使用非隔离的 weak bridge 并在 Task 中 @MainActor 回跳。
        guard let bridgeRef = bridge else { return false }
        let actualLengthCopy = actualFrames
        let lastFlagCopy = isLast
        let expectedTotal = totalFrames
        let expectedSampleRate = sampleRate
        let gen = timelineGen  // 代数捕获：seek/重播后旧 chunk 的回调不得污染新时间轴

        playerNode.scheduleBuffer(
            buffer,
            completionCallbackType: .dataRendered,
            completionHandler: { _ in
                // 非隔离回调
                Task { @MainActor in
                    guard let s = bridgeRef.target else { return }
                    // 旧代数（seek/重播前调度）的 completion 整个忽略：
                    // inFlight 已在 seek 时清零重计，进度与 EOF 同样不可信
                    guard gen == s.timelineGen else { return }

                    s.inFlight = max(0, s.inFlight - 1)
                    s.renderedFrames += AVAudioFramePosition(actualLengthCopy)
                    // 插值锚点随每个 chunk 的播完时刻推进（保持 base+ahead 连续）
                    s.progressAnchorWall = ProcessInfo.processInfo.systemUptime

                    if lastFlagCopy {
                        print("🏁 [FLAC] EOF reached, total=\(expectedTotal), sr=\(expectedSampleRate)")
                        s.state = .ended
                        s.stopPolling()
                    } else if s.state == .playing, let f = s.audioFile {
                        if s.inFlight < s.inFlightTarget {
                            s.enqueueOneChunk(file: f)
                        }
                    }
                }
            }
        )

        return true
    }

    // MARK: - Position Polling

    private func startPolling() {
        stopPolling()
        // Swift 6 concurrency：Timer 闭包默认为 @Sendable，不能直接 MainActor 捕获 self。
        // 通过 bridge 间接访问弱引用，Task @MainActor 跳转。
        guard let bridge = bridge else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in
                bridge.target?.updatePosition()
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// 估算当前真实播放时间
    private func updatePosition() {
        guard sampleRate > 0 else { return }

        // base = 已播完 chunk 的精确位置（.dataRendered completion 即播完时刻）
        let base = Double(renderedFrames) / sampleRate

        // playing 态在 chunk 间隙用单调墙钟插值；chunk 每 0.25s 播完一次并重设锚点，
        // 所以插值最多领先 0.25s 就被校准，不会漂移。paused/ended 不插值（冻结）。
        var est = base
        if state == .playing {
            let ahead = max(0, ProcessInfo.processInfo.systemUptime - progressAnchorWall)
            est = base + ahead
        }

        position = min(duration, max(0, est))
    }
}
