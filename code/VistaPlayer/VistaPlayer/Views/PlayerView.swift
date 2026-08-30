import DesignSystem
import MPVCore
import PlayerKit
import SwiftUI
import UIKit

/// 播放页（§8）：ZStack = 渲染层 + 手势层 + 覆盖层（顶部栏/底部控制条自动隐藏）+ OSD。
/// 手势体系（§4）：双击播放暂停；横滑 seek；左半竖滑亮度 / 右半竖滑音量；
/// 双指缩放画面；单击显隐控制条。
struct PlayerView: View {

    @EnvironmentObject private var model: AppModel
    /// 直接订阅集中播放状态（§2）：位置/状态/轨道等变化驱动界面刷新。
    /// 经 AppModel 中转不会被 SwiftUI 追踪（嵌套 ObservableObject 不传播）。
    @ObservedObject private var info: PlaybackInfo

    init(info: PlaybackInfo) {
        _info = ObservedObject(wrappedValue: info)
    }

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    /// 手势锁定（VLC 风）：锁定后只保留单击显隐控制条，并同时锁定当前屏幕方向
    ///（横竖屏无法切换，解锁后才恢复旋转与手动切换）。
    @State private var gesturesLocked = false
    /// 长按临时倍速（VLC LongPressPlaybackSpeedView 风）。
    @State private var speedBoostActive = false
    @State private var preBoostSpeed: Double = 1.0
    /// 屏幕方向锁定（镜像 OrientationController.shared.isLocked）。
    @State private var orientationLocked = false
    /// 横屏视频自动转横屏每次播放只触发一次（用户手动转回竖屏后不再强制）。
    @State private var didAutoRotate = false

    private enum DragAxis { case horizontal, verticalLeft, verticalRight }
    @State private var dragAxis: DragAxis?
    @State private var seekPreview: TimeInterval?
    @State private var seekStartPosition: TimeInterval = 0
    @State private var previewImage: UIImage?
    @State private var previewTask: Task<Void, Never>?
    @State private var startVolume: Double = 0
    @State private var startBrightness: CGFloat = 0
    @State private var lastMagnification: Double = 1

    private var core: PlayerCore { model.core }
    private var osd: OSDManager { model.osd }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()

                if let renderer = model.renderer {
                    VideoRenderView(renderer: renderer)
                        .ignoresSafeArea()
                }

                // 手势层
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(magnifyGesture)
                    .gesture(dragGesture(size: geometry.size))
                    // 长按临时倍速（§4）：perform 在 0.5s 识别后触发，松开经
                    // onPressingChanged 恢复。必须用修饰符形态——.gesture /
                    // .simultaneousGesture 挂 LongPressGesture 都会吞掉单击/双击
                    //（iOS 26 模拟器 cliclick 注入实测）。
                    .onLongPressGesture(minimumDuration: 0.5) {
                        startSpeedBoost()
                    } onPressingChanged: { pressing in
                        if !pressing { stopSpeedBoost() }
                    }
                    .onTapGesture(count: 2) {
                        guard !gesturesLocked else { return }
                        // loading/stopping 状态下 togglePause 落空，不显示误导性 OSD。
                        guard info.state == .playing || info.state == .paused || info.state == .idle else { return }
                        core.togglePause()
                        let text = info.state == .paused
                            ? L("暂停")
                            : L("播放")
                        osd.show(text,
                                 icon: info.state == .paused ? "pause.fill" : "play.fill")
                        scheduleHide()
                    }
                    .onTapGesture(count: 1) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            controlsVisible.toggle()
                        }
                        scheduleHide()
                    }

                // 覆盖层
                if controlsVisible {
                    VStack {
                        topBar
                        Spacer()
                        bottomBar(isLandscape: geometry.size.width > geometry.size.height)
                    }
                    .transition(.opacity)
                }

                // 加载状态（§8）：state == .loading 时中央转圈。
                if info.state == .loading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text(L("加载中…"))
                            .font(.subheadline)
                            .foregroundStyle(DSColor.textSecondary)
                    }
                }

                // 长按临时倍速横幅。
                if speedBoostActive {
                    VStack {
                        Text(String(format: L("%@× 播放中"),
                                    String(format: "%g", model.settings.longPressSpeed)))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(DSColor.accent.opacity(0.85)))
                            .padding(.top, 96)
                        Spacer()
                    }
                }

                VStack {
                    OSDToastView(manager: osd)
                        .padding(.top, 48)
                    Spacer()
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(!controlsVisible)
        // Home Indicator 延迟隐藏（§6），避免手势区误触。
        .persistentSystemOverlays(.hidden)
        .onChange(of: seekPreview) { _, newValue in
            // 拖动过程中防抖取图（§4 缩略图预览）。
            previewTask?.cancel()
            guard let target = newValue else {
                previewImage = nil
                return
            }
            previewTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                previewImage = await model.thumbnail(for: target)
            }
        }
        .onChange(of: info.videoWidth) { _, _ in autoRotateToLandscapeIfNeeded() }
        .onChange(of: info.videoHeight) { _, _ in autoRotateToLandscapeIfNeeded() }
        .onChange(of: info.state) { _, newState in
            // 进入播放时重新武装自动隐藏：onAppear 调度的任务可能在
            // .loading 超过 3.5s（网络流首缓冲）时落空，之后无人再调度。
            if newState == .playing, controlsVisible { scheduleHide() }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            orientationLocked = OrientationController.shared.isLocked
            didAutoRotate = false
            // PiP 启动失败经 OSD 反馈，不再静默无效。
            model.pip?.onStartFailed = { message in
                if message == "no video stream" {
                    // 无视频流（纯音频/解码失败）：首帧永远等不到，明确告知。
                    osd.show(L("当前媒体没有视频流，无法启动画中画"), icon: "pip")
                } else {
                    osd.show(String(format: L("画中画启动失败：%@"), message), icon: "pip")
                }
            }
            scheduleHide()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            hideTask?.cancel()
        }
    }

    // MARK: - 顶部栏

    private var topBar: some View {
        HStack(spacing: 16) {
            Button {
                model.closePlayer()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
            }

            Button {
                gesturesLocked.toggle()
                // 手势锁定时同时锁定当前屏幕方向；解锁后恢复方向锁按钮自身的状态，
                // 不覆盖用户单独设置的方向锁定。
                OrientationController.shared.setLocked(gesturesLocked || orientationLocked)
                osd.show(
                    gesturesLocked ? L("手势已锁定") : L("手势已解锁"),
                    icon: gesturesLocked ? "lock.fill" : "lock.open"
                )
                scheduleHide()
            } label: {
                Image(systemName: gesturesLocked ? "lock.fill" : "lock.open")
                    .font(.title3)
                    .foregroundStyle(gesturesLocked ? DSColor.accent : DSColor.textPrimary)
            }

            // 方向锁定按钮：手势锁定期间方向必然锁定，禁用以免产生矛盾状态。
            Button {
                let locked = !orientationLocked
                OrientationController.shared.setLocked(locked)
                orientationLocked = locked
                osd.show(
                    locked ? L("已锁定屏幕方向") : L("已解锁屏幕方向"),
                    icon: locked ? "lock.rotation" : "lock.open.rotation"
                )
                scheduleHide()
            } label: {
                Image(systemName: (orientationLocked || gesturesLocked) ? "lock.rotation" : "lock.open.rotation")
                    .font(.title3)
                    .foregroundStyle((orientationLocked || gesturesLocked) ? DSColor.accent : DSColor.textPrimary)
            }
            .disabled(gesturesLocked)
            .opacity(gesturesLocked ? 0.4 : 1)

            Text(info.mediaTitle)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)

            Spacer()

            if let pip = model.pip {
                Button {
                    // 冷启动时首帧要等解码链建好（可达数秒），先给 OSD
                    // 反馈避免"点了没反应"；成功则主窗收起 OSD 随之消失，
                    // 失败由 onStartFailed 覆盖为错误提示。
                    osd.show(L("画中画启动中…"), icon: "pip", duration: 10)
                    pip.start()
                } label: {
                    Image(systemName: "pip")
                        .font(.title3)
                }
            }

            trackMenu(kind: .audio, icon: "waveform",
                      tracks: info.audioTracks,
                      selectedID: info.selectedAudioID)
            trackMenu(kind: .subtitle, icon: "captions.bubble",
                      tracks: info.subtitleTracks,
                      selectedID: info.selectedSubtitleID)
        }
        .foregroundStyle(DSColor.textPrimary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial.opacity(0.6))
    }

    @ViewBuilder
    private func trackMenu(kind: Track.Kind, icon: String, tracks: [Track], selectedID: Int?) -> some View {
        Menu {
            if kind == .subtitle {
                Button {
                    core.selectSubtitle(id: nil)
                } label: {
                    Label(L("关闭"), systemImage: selectedID == nil ? "checkmark" : "")
                }
            }
            ForEach(tracks) { track in
                Button {
                    if kind == .audio {
                        core.selectAudioTrack(id: track.id)
                    } else {
                        core.selectSubtitle(id: track.id)
                    }
                } label: {
                    Label(trackLabel(track), systemImage: selectedID == track.id ? "checkmark" : "")
                }
            }
        } label: {
            Image(systemName: icon)
                .font(.title3)
        }
        .disabled(tracks.isEmpty)
        .opacity(tracks.isEmpty ? 0.4 : 1)
    }

    private func trackLabel(_ track: Track) -> String {
        var parts: [String] = []
        if let title = track.title, !title.isEmpty { parts.append(title) }
        if let language = track.language { parts.append(language.uppercased()) }
        if parts.isEmpty { parts.append(String(format: L("轨道 %lld"), track.id)) }
        if track.isExternal { parts.append(L("(外挂)")) }
        return parts.joined(separator: " · ")
    }

    // MARK: - 底部控制条

    private func bottomBar(isLandscape: Bool) -> some View {
        VStack(spacing: 8) {
            // 缩略图悬浮预览（§4）：拖动 seek 时显示目标时间 + 抽帧图。
            if let target = seekPreview {
                VStack(spacing: 4) {
                    if let previewImage {
                        Image(uiImage: previewImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 160)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    Text(AppModel.formatTime(target))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(DSColor.textPrimary)
                }
                .padding(8)
                .glassPanel(cornerRadius: 12)
            }

            HStack(spacing: 12) {
                Text(AppModel.formatTime(seekPreview ?? info.position))
                    .font(.caption.monospacedDigit())

                Slider(
                    value: Binding(
                        get: { seekPreview ?? info.position },
                        set: { seekPreview = $0 }
                    ),
                    in: 0...max(info.duration, 1),
                    onEditingChanged: { editing in
                        if !editing, let target = seekPreview {
                            core.seek(to: target)
                        }
                        seekPreview = nil
                        scheduleHide()
                    }
                )
                .tint(DSColor.accent)

                Text(AppModel.formatTime(info.duration))
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(DSColor.textSecondary)

            HStack(spacing: 24) {
                Button {
                    Task { try? await core.playPrevious() }
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .disabled(!core.canPlayPrevious)

                Button {
                    core.seek(by: -10)
                    osd.show(L("快退 10s"), icon: "gobackward.10")
                    scheduleHide()
                } label: {
                    Image(systemName: "gobackward.10")
                }

                Button {
                    core.togglePause()
                    // 恢复播放后重新武装自动隐藏（guard 会在暂停态自动落空）。
                    scheduleHide()
                } label: {
                    Image(systemName: info.state == .playing ? "pause.fill" : "play.fill")
                        .font(.title)
                }

                Button {
                    core.seek(by: 10)
                    osd.show(L("快进 10s"), icon: "goforward.10")
                    scheduleHide()
                } label: {
                    Image(systemName: "goforward.10")
                }

                Button {
                    Task { try? await core.playNext() }
                } label: {
                    Image(systemName: "forward.end.fill")
                }
                .disabled(!core.canPlayNext)

                Spacer()

                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0], id: \.self) { speed in
                        Button {
                            core.setSpeed(speed)
                            osd.show(String(format: L("倍速 %@×"), String(format: "%g", speed)),
                                     icon: "gauge.with.dots.needle.67percent")
                        } label: {
                            Label(String(format: L("%@×"), String(format: "%g", speed)),
                                  systemImage: info.speed == speed ? "checkmark" : "")
                        }
                    }
                } label: {
                    Text(String(format: L("%@×"), String(format: "%g", info.speed)))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(minWidth: 44)
                }

                // 横竖屏手动切换（方向锁定或手势锁定时不可用）。
                Button {
                    if OrientationController.shared.toggleOrientation() {
                        osd.show(isLandscape ? L("已切换至竖屏") : L("已切换至横屏"),
                                 icon: isLandscape
                                    ? "rectangle.portrait.rotate"
                                    : "rectangle.landscape.rotate")
                    }
                    scheduleHide()
                } label: {
                    Image(systemName: isLandscape
                          ? "rectangle.portrait.rotate"
                          : "rectangle.landscape.rotate")
                }
                .disabled(orientationLocked || gesturesLocked)
                .opacity((orientationLocked || gesturesLocked) ? 0.4 : 1)
            }
            .foregroundStyle(DSColor.textPrimary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial.opacity(0.6))
    }

    // MARK: - 手势

    /// 长按 0.5s 识别：提速到设置值。
    private func startSpeedBoost() {
        guard !gesturesLocked, info.state == .playing || info.state == .paused else { return }
        preBoostSpeed = info.speed
        core.setSpeed(model.settings.longPressSpeed)
        speedBoostActive = true
    }

    /// 松开：恢复原速。
    private func stopSpeedBoost() {
        guard speedBoostActive else { return }
        core.setSpeed(preBoostSpeed)
        speedBoostActive = false
    }

    /// 横滑 seek / 左半竖滑亮度 / 右半竖滑音量（方向锁定，首次超过阈值时判定）。
    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !gesturesLocked else { return }
                if dragAxis == nil {
                    if abs(value.translation.width) > abs(value.translation.height) {
                        dragAxis = .horizontal
                        seekStartPosition = info.position
                        seekPreview = seekStartPosition
                    } else {
                        var isLeft = value.startLocation.x < size.width / 2
                        if model.settings.invertGestureSides { isLeft.toggle() }
                        dragAxis = isLeft ? .verticalLeft : .verticalRight
                        startVolume = info.volume
                        startBrightness = UIScreen.main.brightness
                    }
                }
                switch dragAxis {
                case .horizontal:
                    // 满幅滑动秒数可在设置中调整（默认 90s）。
                    let delta = Double(value.translation.width / size.width) * Double(model.settings.gestureSeekSeconds)
                    let target = min(max(seekStartPosition + delta, 0), max(info.duration, 0))
                    seekPreview = target
                    let direction = delta >= 0
                        ? L("快进")
                        : L("快退")
                    osd.show(String(format: L("%@ %llds ⇒ %@"),
                                    direction, abs(Int(delta)), AppModel.formatTime(target)),
                             icon: delta >= 0 ? "goforward" : "gobackward", duration: 60)
                case .verticalRight:
                    let volume = min(max(startVolume - Double(value.translation.height / size.height) * 200, 0), 100)
                    core.setVolume(volume)
                    osd.show(String(format: L("音量 %lld%%"), Int(volume)), icon: "speaker.wave.2.fill", duration: 60)
                case .verticalLeft:
                    let brightness = min(max(startBrightness - value.translation.height / size.height * 2, 0), 1)
                    UIScreen.main.brightness = brightness
                    osd.show(String(format: L("亮度 %lld%%"), Int(brightness * 100)), icon: "sun.max.fill", duration: 60)
                case nil:
                    break
                }
            }
            .onEnded { _ in
                if case .horizontal = dragAxis, let target = seekPreview {
                    core.seek(to: target)
                }
                dragAxis = nil
                seekPreview = nil
                osd.dismiss()
                scheduleHide()
            }
    }

    /// 双指缩放画面（mpv video-zoom，§4）。
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !gesturesLocked else { return }
                core.setVideoZoom(lastMagnification * value.magnification)
            }
            .onEnded { value in
                guard !gesturesLocked else { return }
                lastMagnification = min(max(lastMagnification * value.magnification, 1), 4)
                core.setVideoZoom(lastMagnification)
                if lastMagnification > 1.01 {
                    osd.show(String(format: L("缩放 %@×"), String(format: "%.1f", lastMagnification)),
                             icon: "plus.magnifyingglass")
                } else {
                    osd.show(L("原始大小"), icon: "plus.magnifyingglass")
                }
            }
    }

    // MARK: - 横屏自动旋转

    /// 视频尺寸就绪且为横屏时自动转横屏（VLC 风；每次播放只自动一次，可在设置关闭）。
    private func autoRotateToLandscapeIfNeeded() {
        guard !didAutoRotate, model.settings.autoRotateLandscape,
              info.videoWidth > info.videoHeight, info.videoHeight > 0 else { return }
        didAutoRotate = true
        OrientationController.shared.rotateToLandscape()
    }

    // MARK: - 控制条自动隐藏（3.5s，§8）

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            guard info.state == .playing, seekPreview == nil else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                controlsVisible = false
            }
        }
    }
}

#Preview {
    PlayerView(info: PlayerCore().info)
        .environmentObject(AppModel())
}
