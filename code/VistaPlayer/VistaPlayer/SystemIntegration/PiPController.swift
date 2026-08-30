import AVFoundation
import AVKit
import Combine
import MPVCore
import PlayerKit
import UIKit

/// CVPixelBuffer（CVBuffer）不遵从 Sendable；渲染队列 → 主线程的
/// 池化帧传递无共享可变状态，用 unchecked 盒子显式放行。
private nonisolated struct UnsafeSendableBox: @unchecked Sendable {
    let value: CVPixelBuffer
    init(_ value: CVPixelBuffer) { self.value = value }
}

/// 画中画（§6 独立 spike）：libmpv 不直出帧数据，故走
/// GLES 读回 → CVPixelBuffer → AVSampleBufferDisplayLayer →
/// AVPictureInPictureController 链路。音画同步由 mpv 音频时钟保证，
/// PiP 侧喂帧「即到即显」（无效 pts）。
@MainActor
final class PiPController: NSObject {

    /// PiP 显示层。必须真实挂进窗口层级（PiPContainerView），否则 PiP 拉不起来。
    let displayLayer = AVSampleBufferDisplayLayer()

    static var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    private let core: PlayerCore
    private let renderer: GLESVideoRenderer
    private var pipController: AVPictureInPictureController?

    /// PiP 启动失败回调（主线程）；由 UI 层接 OSD，避免静默失败。
    var onStartFailed: ((String) -> Void)?

    /// PiP 激活状态变化回调（主线程）；UI 据此收起/唤回主播放窗。
    var onActiveChanged: ((Bool) -> Void)?

    /// 小窗「恢复」按钮回调（主线程）；唤回主播放窗后再确认 restore 完成。
    var onRestoreRequested: (() -> Void)?

    /// displayLayer 的宿主视图（PiPContainerView 装配时回填）；
    /// 用于启动前确认显示层确已挂入窗口（CALayer 自身查不到 window）。
    weak var hostView: UIView?

    /// 帧格式描述缓存（按尺寸）。
    private var formatDescription: CMVideoFormatDescription?
    private var formatSize: CGSize = .zero

    /// displayLayer 的控制时钟：PiP 小窗进度条以它为准。
    /// 挂到 controlTimebase 并跟随 mpv 播放位置走，进度条与主窗保持一致。
    private var controlTimebase: CMTimebase?

    /// 系统 PiP 只能在前台启动（后台 startPictureInPicture 必失败 -1001）：
    /// 启动任务触发时若已在后台，置此标记，回前台（didBecomeActive）补启动。
    private var pendingForegroundStart = false
    private var foregroundObserver: NSObjectProtocol?

    /// 帧回调留存（换片视频尺寸变化时按新尺寸重挂）；与渲染器挂接状态同步维护。
    private var frameHandler: (@Sendable (CVPixelBuffer) -> Void)?
    /// 最近一次传给渲染器的视频尺寸（去重，避免每帧重挂）。
    private var lastVideoSize: CGSize = .zero
    /// Combine 订阅（播放状态/时长/视频尺寸 → 系统 PiP UI 刷新）。
    private var cancellables = Set<AnyCancellable>()

    init(core: PlayerCore, renderer: GLESVideoRenderer) {
        self.core = core
        self.renderer = renderer
        super.init()
        guard PiPController.isSupported else { return }
        let controller = AVPictureInPictureController(
            contentSource: AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: displayLayer,
                playbackDelegate: self
            )
        )
        controller.delegate = self
        pipController = controller
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pendingForegroundStart else { return }
                self.pendingForegroundStart = false
                // PiP 可能已沿别的路径启动（willStart 会清标记，双保险）。
                guard self.pipController?.isPictureInPictureActive != true else { return }
                PiPDebugLog.log("[PiP] foreground: fire deferred start")
                self.scheduleSystemStart(delay: 0.1)
            }
        }
        // sample buffer 源的播放 UI 是拉取式的：状态/时长变化必须主动
        // invalidatePlaybackState，否则小窗的进度条和播放暂停按钮停留在旧值
        //（duration 晚到的网络流、主窗侧播放暂停都会中招）。
        core.info.$state
            .sink { [weak self] _ in
                self?.pipController?.invalidatePlaybackState()
            }
            .store(in: &cancellables)
        core.info.$duration
            .sink { [weak self] _ in
                self?.pipController?.invalidatePlaybackState()
            }
            .store(in: &cancellables)
        // 换片/下一集分辨率变化：按新尺寸重挂帧回调，否则裁剪比例错误。
        core.info.$videoWidth
            .combineLatest(core.info.$videoHeight)
            .sink { [weak self] width, height in
                self?.updateVideoSize(width: width, height: height)
            }
            .store(in: &cancellables)
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    /// 首帧入列后待启动标记：displayLayer 一帧未喂时启动系统 PiP 必失败
    ///（PGPegasusErrorDomain -1003，PiP 窗口尺寸取自显示层内容）。
    private var awaitingFirstFrame = false

    /// 系统 PiP 启动重试计数与延迟任务：首帧常为纯黑（视频刚打开未出画面），
    /// 立刻 startPictureInPicture 会被系统快照拒绝（AVKitErrorDomain -1001 +
    /// "Snapshot request annulled"）；延迟启动 + 有限次自动重试扛过时序窗口。
    private var startAttempts = 0
    private var startWorkItem: DispatchWorkItem?

    /// 开启 PiP：挂接渲染器帧读回，等首帧真正入列后再启动系统 PiP。
    func start() {
        guard pipController != nil else { return }
        // displayLayer 未入窗/零尺寸时 startPictureInPicture 必然失败；
        // 提前拦截并反馈，避免挂接帧读回后空转（BUG-08 同款路径）。
        PiPDebugLog.log("[PiP] start: possible=%d inWindow=%d bounds=%@",
              pipController?.isPictureInPicturePossible ?? false,
              hostView?.window != nil,
              NSCoder.string(for: displayLayer.bounds))
        guard hostView?.window != nil, !displayLayer.bounds.isEmpty else {
            onStartFailed?("display layer not in window")
            return
        }
        // 已在等首帧（连点）：只补一次渲染触发，不重复 flush/挂接。
        guard !awaitingFirstFrame else {
            renderer.renderFrame()
            return
        }
        displayLayer.flush()
        awaitingFirstFrame = true
        startAttempts = 0
        installTimebase()
        // 视频内容尺寸交给渲染器：PiP 帧走离屏渲染（纯画面、去信箱黑边），
        // 直接读屏幕 FBO 会把竖屏比例和黑边一起送进 PiP 窗口。
        // 帧回调留存到 frameHandler：换片分辨率变化时按新尺寸重挂（C）。
        let videoSize = CGSize(width: max(core.info.videoWidth, 0),
                               height: max(core.info.videoHeight, 0))
        lastVideoSize = videoSize
        let handler: @Sendable (CVPixelBuffer) -> Void = { [weak self] pixelBuffer in
            // CVPixelBuffer 无 Sendable 遵从；池化缓冲跨线程传递是安全的。
            let box = UnsafeSendableBox(pixelBuffer)
            DispatchQueue.main.async {
                self?.enqueue(box.value)
            }
        }
        frameHandler = handler
        renderer.setPiPFrameHandler(handler, videoSize: videoSize)
        // 暂停时 mpv 不产生新帧；主动触发一次渲染（FBO 保留上一帧内容，
        // 读回不受影响），保证暂停态也能尽快喂入首帧。
        renderer.renderFrame()
        // 冷启动期间 mpv 重建解码链会长时间占住核心锁，renderQueue 上的
        // 挂接/补帧全部积压（liveness 都打不出来）——每 0.5s 持续补踢，
        // 队列一恢复立即出帧，无需用户反复点。
        kickUntilFirstFrame()
        // 无帧超时诊断：1s / 3s 各抓一次活性快照，区分「短暂卡住自愈」
        // 与「队列永久卡死」（liveness 始终不出现 = 队列卡死）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self, renderer] in
            guard let self, self.awaitingFirstFrame else { return }
            PiPDebugLog.log("[PiP] start timeout: no frame within 1s")
            renderer.logPiPLiveness()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self, renderer] in
            guard let self, self.awaitingFirstFrame else { return }
            PiPDebugLog.log("[PiP] start timeout: still no frame after 3s")
            renderer.logPiPLiveness()
            // 无视频流快速失败：纯音频/视频流解码失败的媒体永远等不到首帧，
            // 不取消挂起的话之后每次点击都只是空踢（"有时失败"的卡死态）。
            // 视频流存在但冷启动解码慢（videoWidth>0 或仍在加载）则继续等自愈。
            let hasNoVideoStream = self.core.info.videoWidth <= 0
                && (self.core.info.state == .playing || self.core.info.state == .paused)
            if hasNoVideoStream {
                PiPDebugLog.log("[PiP] give up: no video stream")
                self.awaitingFirstFrame = false
                self.frameHandler = nil
                self.renderer.setPiPFrameHandler(nil)
                self.onStartFailed?("no video stream")
            }
        }
    }

    /// 等首帧期间持续补踢渲染（最多 20 次 / 10s）；首帧入列或 stop 后自停。
    private func kickUntilFirstFrame(attempt: Int = 0) {
        guard awaitingFirstFrame, attempt < 20 else { return }
        renderer.renderFrame()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.kickUntilFirstFrame(attempt: attempt + 1)
        }
    }

    /// 关闭 PiP 并停帧读回（恢复全量渲染性能）。
    func stop() {
        awaitingFirstFrame = false
        pendingForegroundStart = false
        startWorkItem?.cancel()
        startWorkItem = nil
        frameHandler = nil
        renderer.setPiPFrameHandler(nil)
        renderer.exitSoftwarePiPMode()
        pipController?.stopPictureInPicture()
        displayLayer.flushAndRemoveImage()
        if let timebase = controlTimebase {
            CMTimebaseSetRate(timebase, rate: 0)
        }
    }

    /// 换片分辨率变化时按新尺寸重挂帧回调（仅 PiP 帧读回挂接期间）。
    private func updateVideoSize(width: Int, height: Int) {
        guard let frameHandler else { return }
        let size = CGSize(width: max(width, 0), height: max(height, 0))
        guard size.width > 0, size.height > 0, size != lastVideoSize else { return }
        lastVideoSize = size
        renderer.setPiPFrameHandler(frameHandler, videoSize: size)
    }

    /// 延迟启动系统 PiP：等 displayLayer 多铺几帧再启动，
    /// 避免系统快照取到黑帧被拒；-1001 重试也走这条。
    private func scheduleSystemStart(delay: TimeInterval) {
        startWorkItem?.cancel()
        startAttempts += 1
        let attempt = startAttempts
        let item = DispatchWorkItem { [weak self] in
            guard let self, let pipController = self.pipController else { return }
            // 系统 PiP 只能在前台启动（后台 startPictureInPicture 必失败
            // -1001）：已在后台则挂起，回前台（didBecomeActive）补启动。
            guard UIApplication.shared.applicationState != .background else {
                PiPDebugLog.log("[PiP] defer start: app in background (attempt %d)", attempt)
                self.pendingForegroundStart = true
                return
            }
            PiPDebugLog.log("[PiP] startPictureInPicture (attempt %d)", attempt)
            pipController.startPictureInPicture()
        }
        startWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // MARK: - 进度条时钟

    /// 创建并挂接控制时钟；PiP 窗口据此绘制进度条。
    private func installTimebase() {
        if controlTimebase == nil {
            var timebase: CMTimebase?
            guard CMTimebaseCreateWithSourceClock(
                allocator: kCFAllocatorDefault,
                sourceClock: CMClockGetHostTimeClock(),
                timebaseOut: &timebase
            ) == noErr, let timebase else { return }
            controlTimebase = timebase
        }
        displayLayer.controlTimebase = controlTimebase
        syncTimebase(force: true)
    }

    /// 时钟对齐 mpv 播放位置：速率跟随播放/暂停与倍速；漂移超阈值（seek 等）
    /// 时强制重置时间，保证小窗进度条与主窗同步。
    private func syncTimebase(force: Bool = false) {
        guard let timebase = controlTimebase else { return }
        let playing = core.info.state == .playing
        let position = core.info.position
        let currentRate = CMTimebaseGetRate(timebase)
        // 倍速播放时时钟要按倍速走，否则小窗进度条只有真实进度的 1/speed。
        let speed = core.info.speed
        let targetRate: Float64 = playing ? Float64(speed > 0 ? speed : 1.0) : 0.0
        if force || currentRate != targetRate {
            CMTimebaseSetTime(timebase, time: CMTime(seconds: position, preferredTimescale: 600))
            CMTimebaseSetRate(timebase, rate: targetRate)
            return
        }
        guard playing else { return }
        let timebaseSeconds = CMTimebaseGetTime(timebase).seconds
        if timebaseSeconds.isNaN || abs(timebaseSeconds - position) > 1.0 {
            CMTimebaseSetTime(timebase, time: CMTime(seconds: position, preferredTimescale: 600))
        }
    }

    // MARK: - 喂帧（主线程）

    private func enqueue(_ pixelBuffer: CVPixelBuffer) {
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer),
                          height: CVPixelBufferGetHeight(pixelBuffer))
        if size != formatSize {
            formatSize = size
            formatDescription = nil
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescriptionOut: &formatDescription
            )
        }
        guard let formatDescription else { return }
        // 无效 pts + DisplayImmediately 附件 → 到帧立即显示（见下方附件设置）。
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: .invalid,
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return }
        // DisplayImmediately：入列即渲染，不走时间轴调度（mpv 音频时钟已保证
        // 音画同步）。仅给无效 pts 不够——PiP 接管后未调度的帧不显示（灰窗）。
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0),
                                     to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        displayLayer.enqueue(sampleBuffer)
        // 显示层进入 failed 态（FigVideoQueueRemote 报错）后 enqueue 全被丢弃，
        // 小窗黑屏但无任何回调——每帧检查一次，failed 即 flush 自愈。
        if displayLayer.status == .failed {
            PiPDebugLog.log("[PiP] displayLayer failed, flush: %@",
                  displayLayer.error?.localizedDescription ?? "unknown")
            displayLayer.flush()
        }
        // 每帧对一次时钟：跟随播放速率，seek 跳变也在此收敛。
        syncTimebase()
        // 首帧入列后延迟启动系统 PiP：立刻启动会被系统快照
        // 取到黑帧拒绝（-1001）；延迟期间帧流持续，显示层内容稳定。
        if awaitingFirstFrame {
            awaitingFirstFrame = false
            PiPDebugLog.log("[PiP] first frame enqueued (%dx%d), scheduling PiP start", Int(size.width), Int(size.height))
            scheduleSystemStart(delay: 0.25)
        }
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension PiPController: AVPictureInPictureControllerDelegate {

    func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        PiPDebugLog.log("[PiP] willStart")
        // 启动已成功，取消可能仍在排队的重试，防止重复 startPictureInPicture。
        startWorkItem?.cancel()
        startWorkItem = nil
        startAttempts = 0
        pendingForegroundStart = false
        // 尽早收起主窗并切换隐藏渲染宿主：与系统 PiP 动画并行，
        // 避免 didStart 才收起的串行顿挫；渲染宿主同步替换、帧源不断。
        onActiveChanged?(true)
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        PiPDebugLog.log("[PiP] didStart")
    }

    func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        PiPDebugLog.log("[PiP] willStop")
        // 提前唤回主窗（恢复与 X 关闭都会走到）：渲染层在主窗弹出前完成
        // attach 与首帧呈现，消除 didStop 才弹窗的黑屏空窗。
        onRestoreRequested?()
    }

    /// 从 PiP 恢复全屏 UI：先唤回主播放窗（fullScreenCover 重新呈现），再确认。
    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStop completionHandler: @escaping (Bool) -> Void
    ) {
        onRestoreRequested?()
        completionHandler(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        PiPDebugLog.log("[PiP] didStop")
        frameHandler = nil
        renderer.setPiPFrameHandler(nil)
        // 若正处于后台软渲染：前台则换回 GL，后台则内部记标记推迟重建。
        renderer.exitSoftwarePiPMode()
        displayLayer.flushAndRemoveImage()
        if let timebase = controlTimebase {
            CMTimebaseSetRate(timebase, rate: 0)
        }
        onActiveChanged?(false)
        // 恢复后活性快照：主窗黑屏回归排查（glLayer/drawable/fbo 是否重建）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [renderer] in
            PiPDebugLog.log("[PiP] post-stop liveness +0.5s")
            renderer.logPiPLiveness()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [renderer] in
            PiPDebugLog.log("[PiP] post-stop liveness +2s")
            renderer.logPiPLiveness()
        }
    }

    /// PiP 启动失败（如 displayLayer 尚未入窗、快速连点）：-1001 多为系统
    /// 快照/时序的暂时失败，帧流保持不断，最多自动重试 3 次；最终失败才
    /// 摘除帧读回并上报 OSD（否则渲染器会以约 30fps 持续 glReadPixels 空转）。
    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        let nsError = error as NSError
        PiPDebugLog.log("[PiP] failedToStart: %@ (%@ %ld), attempt %d",
              nsError.localizedDescription, nsError.domain, nsError.code, startAttempts)
        if startAttempts < 3 {
            scheduleSystemStart(delay: 0.6)
            return
        }
        startAttempts = 0
        frameHandler = nil
        renderer.setPiPFrameHandler(nil)
        awaitingFirstFrame = false
        onStartFailed?("\(error.localizedDescription) (\(nsError.domain) \(nsError.code))")
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension PiPController: AVPictureInPictureSampleBufferPlaybackDelegate {

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        if playing != (core.info.state == .playing) {
            core.togglePause()
        }
        syncTimebase(force: true)
        pictureInPictureController.invalidatePlaybackState()
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        core.seek(by: skipInterval.seconds)
        syncTimebase(force: true)
        pictureInPictureController.invalidatePlaybackState()
        completionHandler()
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        // 时长已知（本地/点播）：回报真实区间，小窗显示进度条；
        // 进度推进由 displayLayer.controlTimebase（对齐 mpv 位置）驱动。
        let duration = core.info.duration
        if duration > 0, duration.isFinite {
            return CMTimeRange(start: .zero,
                               duration: CMTime(seconds: duration, preferredTimescale: 600))
        }
        // 时长未知（直播等）：回报无限区间，系统按直播样式显示（无进度条）。
        // 注意：回报具体时长但时间轴不动会被系统判定播放异常，PiP 起即停/灰窗。
        return CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        core.info.state != .playing
    }
}
