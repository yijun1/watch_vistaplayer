//
//  WatchPlayerView.swift
//  VistaPlayer Watch App
//
//  播放页 —— 汽水音乐极简深色风：
//
//  ┌──────────────────────────────────────────────┐
//  │ [←]                              [播放队列]  │ ← 顶栏：左上返回 / 右上队列
//  │                                              │
//  │            舞台区（唱片 / VideoPlayer）         │ ← 上半幅
//  │                                              │
//  │     曲名 · 副标题（白标题 + 弱化副标题）       │ ← 深色 sheet：曲名区
//  │                                              │
//  │  ── ─ ─ ─ ─ 深色 sheet 顶切圆角 ─ ─ ─ ─ ─    │
//  │ 🔊  ⏮  ▶(大白圆) ⏭   🔁                  │ ← 控制栏 5 图标
//  │              列表循环（模式小字）            │ ← 当前播放模式常驻标签
//  │ 00:34  ▓▓▓▓▓░░░░░░░░░░░          -03:35     │ ← 进度条 左已用 右剩余
//  └──────────────────────────────────────────────┘
//
//  样式关键词（深色极简）:
//  - 控制栏 + 进度条：深色 sheet（白 7%），顶部切圆角（topLeft/topRight）
//  - 曲名卡：同一深色 sheet（与控制栏视觉连续）
//  - 5 图标：白色 SF Symbol，播放键=大白圆黑图标；末位为播放模式三合一按钮
//    （列表循环→随机→单曲，图标 repeat/shuffle/repeat.1，下方小字常驻显示当前模式）
//  - 左上：返回 chevron.left.circle.fill；右上：list.bullet.circle.fill（队列）
//  - 左时间正（MM:SS），右时间负（-MM:SS）
//  - 唱片 15fps 手动驱动，倍速越高旋转越快

import SwiftUI
import AVFoundation
import AVKit
import WatchKit
import Combine

/// 完整播放器视图（严格按参考图 1:1）
struct WatchPlayerView: View {
    let file: WatchMediaFile
    @EnvironmentObject var appModel: WatchAppModel
    // 直接订阅播放核心/设置：否则 player.state、settings.shuffleEnabled 等
    // @Published 变化不会触发本视图重绘（appModel 不转发子对象通知），
    // 导致播放/暂停图标、shuffle/loop 高亮在操作后停留在旧状态。
    @EnvironmentObject private var player: WatchPlayerCore
    @EnvironmentObject private var settings: WatchAppSettings
    @Environment(\.dismiss) private var dismiss

    // 数字表冠 seek
    @State private var crownAccumulator: Double = 0
    // 播放位置定期保存
    @State private var tickTimer: Timer?
    // 唱片持续旋转（角度累计，15fps 手动驱动）
    @State private var discRotation: Double = 0
    @State private var discTimer: Timer?
    // 播放状态自动变化时，根据新状态调整旋转
    @State private var wasPlaying: Bool = false
    // —— watchOS 无 Menu，用 confirmationDialog 替代 ——
    @State private var showVolumeSheet = false
    @State private var showRateSheet = false
    @State private var showQueueSheet = false
    // 倍速循环切换的瞬时 toast（约 0.8s 自动消失）
    @State private var transientToast: String? = nil
    @State private var toastGeneration: Int = 0
    // 视频全屏模式（仅 !isAudioOnly 时可用）
    @State private var isFullscreen = false
    @State private var fullscreenControlsVisible = true
    @State private var fullscreenHideTask: Task<Void, Never>?
    // 音频全屏歌词层（仅 isAudioOnly 且已加载到歌词时可达）
    @State private var showLyrics = false

    init(file: WatchMediaFile) {
        self.file = file
        print("🎬 [PlayerView] init: \(file.fileName), id=\(file.id), exists=\(FileManager.default.fileExists(atPath: file.filePath))")
    }

    var body: some View {
        let _ = print("🎬 [PlayerView] body BEGIN, state=\(player.state.rawValue), isAudioOnly=\(player.isAudioOnly)")
        ZStack(alignment: .top) {
            // 全局：纯黑背景（舞台下方留白）
            Color.black.ignoresSafeArea()

            // 主列：舞台(上) → 曲名+控制(下，合并同一块米白渐变背景)
            VStack(spacing: 0) {
                // —— 1. 顶部舞台：唱片 / VideoPlayer ——
                stageArea
                    .frame(maxWidth: .infinity)

                // —— 2 & 3 合并：曲名卡 + 控制栏 & 进度条（同一块米白背景，顶切圆角）——
                infoAndControlArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            // 顶栏：左上返回 / 右上队列（叠在舞台上）
            topBar
                .padding(.top, 4)
                .padding(.horizontal, 8)

            // 状态：loading / error
            if player.state == .loading || player.isBuffering {
                CenterToastView(icon: "progress.indicator", text: L("加载中…"))
            } else if player.state == .error {
                CenterToastView(
                    icon: "exclamationmark.triangle",
                    text: player.error ?? L("播放失败"),
                    isError: true
                )
            }

            // 瞬时 toast（倍速循环切换 / FLAC 倍速锁提示），不拦截触控
            if let toast = transientToast {
                Text(toast)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.black.opacity(0.65))
                    )
                    .allowsHitTesting(false)
            }

            // 视频全屏层（仅视频时可达）
            if isFullscreen, !player.isAudioOnly, let p = player.avPlayer {
                fullscreenVideoLayer(p)
                    .transition(.opacity)
                    .zIndex(1)
            }

            // 音频全屏歌词层（最顶层，仅音频且有歌词时可达）
            if showLyrics, player.isAudioOnly, !player.lyrics.isEmpty {
                WatchLyricsView(onClose: { showLyrics = false })
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isFullscreen)
        .animation(.easeInOut(duration: 0.2), value: showLyrics)
        .animation(.easeInOut(duration: 0.15), value: transientToast)
        .background(Color.black)
        .onAppear {
            print("🎬 [PlayerView] onAppear ENTER")
            startPlayback()
            print("🎬 [PlayerView] onAppear — startPlayback done")
            startPositionPolling()
            print("🎬 [PlayerView] onAppear — position polling done")
            startDiscAnimationDriver()
            print("🎬 [PlayerView] onAppear EXIT (all inits done)")
        }
        .onDisappear {
            print("🎬 [PlayerView] onDisappear ENTER")
            stopPositionPolling()
            stopDiscAnimationDriver()
            saveFinalPosition()
            // —— 后台音频：音频文件且开启「后台音频」→ 退出播放页（锁屏/垂腕）继续播放；
            //    视频或开关关闭 → 正常停止。切歌换曲时旧视图 onDisappear 也不打断新流。
            let keepPlaying = player.isAudioOnly && settings.backgroundAudioEnabled
            if !keepPlaying {
                player.stop()
            } else {
                // 返回主页瞬间主动刷新一次 Now Playing（标题/封面/播放态），
                // 确保系统仍把我们登记为 Now Playing App，后台音频不被挂起
                appModel.nowPlaying.updateNowPlayingInfo()
            }
            print("🎬 [PlayerView] onDisappear EXIT (keepPlaying=\(keepPlaying))")
        }
        .onChange(of: player.state) { _, newState in
            if newState == .playing && !wasPlaying {
                startDiscAnimationDriver()
            } else if newState != .playing && wasPlaying {
                stopDiscAnimationDriver()
            }
            wasPlaying = (newState == .playing)
        }
        // 切歌（含后台连播 sheet 重建）后退出歌词层
        .onChange(of: player.currentFile?.id) { _, _ in
            showLyrics = false
        }
        .digitalCrownRotation($crownAccumulator, from: -100, through: 100, by: 1)
        .onChange(of: crownAccumulator) { _, newValue in
            handleCrownDelta(newValue)
        }
        // —— watchOS 无 Menu：音量用表冠精调面板（sheet），倍速用 confirmationDialog ——
        .sheet(isPresented: $showVolumeSheet) {
            WatchVolumeView()
                .environmentObject(player)
        }
        .confirmationDialog(L("倍速"), isPresented: $showRateSheet, titleVisibility: .visible) {
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                Button(String(format: "%.2gx", r)) {
                    print("⚡️ [Rate] 用户选择倍速: \(r)")
                    applyRate(r)
                }
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text(String(format: L("当前：%@"), String(format: "%.2gx", player.playbackRate)))
        }
        // —— 播放队列面板：sheet 弹出真实队列列表（含快进退 ±15s / 随机 / 循环）——
        .sheet(isPresented: $showQueueSheet) {
            WatchQueueView()
        }
    }

    // MARK: - 顶栏（参考图：左上 ← 返回 / 右上 ♪♪ 播放队列）

    @ViewBuilder
    private var topBar: some View {
        VStack {
            HStack(spacing: 0) {
                backButton
                Spacer()
                // 右一：倍速胶囊；右二：队列
                ratePillButton
                    .padding(.trailing, 6)
                queueButton
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var backButton: some View {
        // —— 关键：watchOS 小尺寸 RoundedRectangle 内 Button + .plain 的 action 偶发被吞。
        //    外层空 Button(无 action) 仅保"可点击控件"语义；contentShape + onTapGesture 保证命中
        //    测试范围 = 整个 frame（Rectangle），不会出现"点了没反应"。
        Button(action: { /* no-op */ }) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.45))
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 30, height: 28)
            .contentShape(Rectangle())
            .onTapGesture {
                print("⚡️ [Back] 用户点击返回按钮，dismiss")
                dismiss()
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var queueButton: some View {
        Button(action: { /* no-op */ }) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.45))
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 30, height: 28)
            .contentShape(Rectangle())
            .onTapGesture {
                print("⚡️ [Queue] 用户点击播放队列按钮，弹出 confirmationDialog")
                showQueueSheet = true
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var ratePillButton: some View {
        Button(action: { /* no-op */ }) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.black.opacity(0.45))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                Text(String(format: "%.1gx", player.playbackRate))
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .frame(width: 32, height: 18)
            .contentShape(Rectangle())
            // 单击 = 循环切档（1.0→1.25→1.5→2.0→0.5→0.75→1.0）；
            // 长按 = 弹完整档位列表（confirmationDialog）
            .onTapGesture { cycleRate() }
            .onLongPressGesture(minimumDuration: 0.5) {
                guard !player.isRateLocked else { cycleRate(); return } // 锁定时走同一提示
                showRateSheet = true
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 倍速（单击循环 / 长按列表 / FLAC 锁提示 / 持久化为默认倍速）

    /// 单击胶囊循环到下一档；FLAC fallback 路由倍速固定 1.0x，只提示不切换
    private func cycleRate() {
        if player.isRateLocked {
            showTransientToast(L("该格式倍速固定 1.0x"))
            WKInterfaceDevice.current().play(.failure)
            return
        }
        let steps: [Double] = [1.0, 1.25, 1.5, 2.0, 0.5, 0.75]
        let idx = steps.firstIndex { abs($0 - player.playbackRate) < 0.01 } ?? (steps.count - 1)
        let next = steps[(idx + 1) % steps.count]
        applyRate(next)
    }

    /// 应用倍速：生效 + 记忆为「默认倍速」（与设置页联动）+ 触觉 + toast
    private func applyRate(_ r: Double) {
        player.setRate(r)
        settings.defaultPlaybackRate = r
        WKInterfaceDevice.current().play(.click)
        showTransientToast(String(format: "%.2gx", r))
    }

    /// 中央瞬时 toast（约 0.8s），连续触发时刷新计时
    private func showTransientToast(_ text: String) {
        transientToast = text
        toastGeneration += 1
        let gen = toastGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if toastGeneration == gen { transientToast = nil }
        }
    }

    // MARK: - 舞台（唱片 / VideoPlayer）

    @ViewBuilder
    private var stageArea: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height) * 0.90
            ZStack {
                if player.isAudioOnly {
                    rotatingDisc(size: size)
                } else {
                    if let player = player.avPlayer {
                        VideoPlayer(player: player)
                            .disabled(true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // 全屏入口：舞台右下角按钮 + 单击舞台视频区（仅视频时）
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                fullscreenButton
                                    .padding(.trailing, 2)
                                    .padding(.bottom, 2)
                            }
                        }
                    } else {
                        Color.black
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                if player.isAudioOnly {
                    // 音频：单击唱片进全屏歌词（无歌词时保持现状不响应）
                    if !player.lyrics.isEmpty {
                        showLyrics = true
                        WKInterfaceDevice.current().play(.click)
                    }
                } else if player.avPlayer != nil {
                    enterFullscreen()
                }
            }
            // —— watchOS AVPlayer 输出通道必须挂 VideoPlayer，纯音频后台保一个 0x0
            .background(
                Group {
                    if player.isAudioOnly, let p = player.avPlayer {
                        VideoPlayer(player: p)
                            .frame(width: 0, height: 0)
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            )
        }
        // 手表屏幕：舞台至少 90，最多 98（留足 3/5 空间给米白控制卡）
        .frame(minHeight: 90, maxHeight: 98)
    }

    /// 全屏入口按钮（仅视频时显示在舞台右下角）
    @ViewBuilder
    private var fullscreenButton: some View {
        Button(action: { /* no-op */ }) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.45))
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 26, height: 22)
            .contentShape(Rectangle())
            .onTapGesture { enterFullscreen() }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("全屏"))
    }

    // MARK: - 视频全屏

    /// 进入全屏：显示控制层并启动 3s 自动隐藏
    private func enterFullscreen() {
        isFullscreen = true
        fullscreenControlsVisible = true
        scheduleFullscreenControlsAutohide()
        WKInterfaceDevice.current().play(.click)
    }

    private func exitFullscreen() {
        fullscreenHideTask?.cancel()
        isFullscreen = false
        WKInterfaceDevice.current().play(.click)
    }

    /// 单击全屏画面：切换控制层显隐（重新显示时重置 3s 自动隐藏计时）
    private func toggleFullscreenControls() {
        fullscreenControlsVisible.toggle()
        if fullscreenControlsVisible { scheduleFullscreenControlsAutohide() }
    }

    private func scheduleFullscreenControlsAutohide() {
        fullscreenHideTask?.cancel()
        fullscreenHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.25)) { fullscreenControlsVisible = false }
            }
        }
    }

    /// 全屏层：同一份 AVPlayer 流满屏显示（进出全屏不重新 open，播放不中断）。
    /// 控制层：左上关闭 / 中央播放暂停 / 底部进度条（复用 progressBarAndTimes）。
    @ViewBuilder
    private func fullscreenVideoLayer(_ p: AVPlayer) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: p)
                .disabled(true)
                .ignoresSafeArea()

            if fullscreenControlsVisible {
                VStack(spacing: 0) {
                    // 左上：退出全屏
                    HStack {
                        Button(action: { /* no-op */ }) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.black.opacity(0.45))
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 30, height: 28)
                            .contentShape(Rectangle())
                            .onTapGesture { exitFullscreen() }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("退出全屏"))
                        Spacer()
                    }
                    .padding(.top, 4)
                    .padding(.horizontal, 8)

                    Spacer()

                    // 中央：播放 / 暂停
                    Button(action: { /* no-op */ }) {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(0.9))
                            Image(systemName: player.state == .playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .heavy))
                                .foregroundStyle(.black)
                                .offset(x: player.state == .playing ? 0 : 1.2)
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            player.togglePause()
                            scheduleFullscreenControlsAutohide()
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    // 底部：进度条（复用主界面的拖动 seek 实现）
                    progressBarAndTimes
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { toggleFullscreenControls() }
    }

    @ViewBuilder
    private func rotatingDisc(size: CGFloat) -> some View {
        let sz = min(size, 92)
        ZStack {
            // 外圈（碟面）：深橘棕 → 近黑 的径向渐变
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.30, green: 0.18, blue: 0.10),
                            Color(red: 0.14, green: 0.08, blue: 0.04),
                            Color.black
                        ],
                        center: .center,
                        startRadius: sz * 0.08,
                        endRadius: sz * 0.55
                    )
                )
                .overlay(
                    // 细密 12 圈同心圆刻纹
                    ForEach(0..<12, id: \.self) { i in
                        Circle()
                            .stroke(Color.white.opacity(0.04 + 0.002 * Double(i)), lineWidth: 0.5)
                            .padding(CGFloat(i) * (sz / 48))
                    }
                )

            // 中心：专辑封面（有内嵌封面时放大显示）或品牌橙类型标签
            if let art = player.artwork {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFill()
                    .frame(width: sz * 0.66, height: sz * 0.66)
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .stroke(Color.black.opacity(0.35), lineWidth: 1)
                    )
            } else {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                WatchTheme.accent.opacity(0.95),
                                WatchTheme.accent.opacity(0.72)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: sz * 0.28, height: sz * 0.28)
                    .overlay(
                        Image(systemName: file.symbolName)
                            .font(.system(size: sz * 0.13, weight: .bold))
                            .foregroundStyle(.white)
                    )
            }

            // 中心针孔
            Circle()
                .fill(Color.black)
                .frame(width: sz * 0.07, height: sz * 0.07)
        }
        .frame(width: sz, height: sz)
        .shadow(color: Color.orange.opacity(0.18), radius: 10, x: 0, y: 4)
        .overlay(
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.18), .clear, .white.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .rotationEffect(.degrees(discRotation))
        .animation(nil, value: discRotation) // 手动线性驱动，不插值
    }

    // MARK: - 曲名 + 控制区（深色底 sheet，顶切圆角 —— 汽水音乐极简风）

    @ViewBuilder
    private var infoAndControlArea: some View {
        VStack(spacing: 0) {
            // —— 2. 曲名 + 副标题 ——
            infoCard
                .padding(.top, 6)

            // —— 3A. 控制栏（5 图标：音量/上一首/播放暂停/下一首/播放模式）——
            controlBar
                .padding(.top, 2)

            // watchOS 无「悬停」概念：控制栏下方常驻小字标明当前播放模式
            Text(playModeTitle)
                .font(.system(size: 8, weight: .medium, design: .rounded))
                .foregroundStyle(WatchTheme.textTertiary)
                .padding(.bottom, 2)

            // —— 3B. 进度条 + 左正右负时间 ——
            progressBarAndTimes
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .background(
            // —— 深色底 sheet（白 7%），与上方黑色舞台自然衔接 ——
            Color(white: 0.07)
            .cornerRadius(12, corners: [.topLeft, .topRight])
            .ignoresSafeArea(edges: .bottom)
        )
    }

    // MARK: - 曲名卡

    @ViewBuilder
    private var infoCard: some View {
        VStack(alignment: .center, spacing: 3) {
            Text(fileNamePrimary)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(WatchTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)

            Text(subtitle)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(WatchTheme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 8)
    }

    private var fileNamePrimary: String {
        let ns = file.fileName as NSString
        return ns.deletingPathExtension
    }

    private var subtitle: String {
        // 参考图：主标题 "So Incredible"，副标题 "公众号: 阿乐资源库 - Nocturnal (Japan ... Edition)"
        // 我们语义：EXT · 大小（保持与截图两行体量比例一致）
        let ext = file.fileExtension.isEmpty ? "FILE" : file.fileExtension.uppercased()
        return "\(ext) · \(file.formattedSize)"
    }

    // MARK: - 控制栏（5 图标）
    // 顺序严格：🔊 音量 | ⏮ 上一首 | ▶ 播放(大白圆 最大) | ⏭ 下一首 | 🔁 播放模式（三合一）

    @ViewBuilder
    private var controlBar: some View {
        HStack(alignment: .center, spacing: 4) {
            // 1. 🔊 音量
            Button(action: { /* no-op */ }) {
                Image(systemName: volumeIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        print("⚡️ [Volume] 用户点击音量，showVolumeSheet=true")
                        if showVolumeSheet { showVolumeSheet = false }
                        showVolumeSheet = true
                    }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, minHeight: 30)

            // 2. ⏮ 上一首（播放队列切歌；±15s 快进退在队列面板 / 表冠 seek）
            ctrl(icon: "backward.end.fill", size: 17) {
                appModel.playPrevious()
            }

            // 3. ▶ 播放 / 暂停：大白圆 + 柔和阴影（汽水音乐极简风，视觉焦点）
            Button(action: { /* no-op */ }) {
                ZStack {
                    Circle()
                        .fill(Color.white)
                    Image(systemName: player.state == .playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(.black)
                        .offset(x: player.state == .playing ? 0 : 1.2)
                }
                .frame(width: 38, height: 38)
                .shadow(color: Color.black.opacity(0.22), radius: 4, x: 0, y: 2)
                .contentShape(Rectangle())
                .onTapGesture {
                    print("⚡️ [Play] 用户点击播放/暂停（当前状态=\(player.state.rawValue)）")
                    player.togglePause()
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)

            // 4. ⏭ 下一首（播放队列切歌；±15s 快进退在队列面板 / 表冠 seek）
            ctrl(icon: "forward.end.fill", size: 17) {
                appModel.playNext()
            }

            // 5. 播放模式（三合一按钮）：列表循环(默认) → 随机 → 单曲 → 列表循环
            ctrl(
                icon: playModeIcon,
                size: 15,
                active: true,
                action: cyclePlayMode
            )
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 播放模式（三态合一：列表循环 / 随机 / 单曲）

    private enum PlayMode {
        case listAll, shuffle, one
    }

    /// 当前播放模式。persisted loopMode=.off 为历史遗留值（UI 已无「关」入口），
    /// 显示上归入列表循环，点击一次即进入正常三态循环。
    private var playMode: PlayMode {
        if settings.shuffleEnabled { return .shuffle }
        return settings.loopMode == .one ? .one : .listAll
    }

    private var playModeIcon: String {
        switch playMode {
        case .listAll: return "repeat"
        case .shuffle: return "shuffle"
        case .one:     return "repeat.1"
        }
    }

    private var playModeTitle: String {
        switch playMode {
        case .listAll: return L("列表循环")
        case .shuffle: return L("随机播放")
        case .one:     return L("单曲循环")
        }
    }

    /// 点击切换：列表循环 → 随机（列表顺序打乱，整库轮播）→ 单曲 → 列表循环
    private func cyclePlayMode() {
        switch playMode {
        case .listAll:
            settings.shuffleEnabled = true
        case .shuffle:
            settings.shuffleEnabled = false
            settings.loopMode = .one
        case .one:
            settings.loopMode = .all
        }
        print("🔁 [Mode] 播放模式 → \(playModeTitle)")
        WKInterfaceDevice.current().play(.click)
    }

    /// 控制按钮（深色极简风：默认白色 SF Symbol，激活态品牌橙）
    @ViewBuilder
    private func ctrl(icon: String,
                      size: CGFloat,
                      active: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(
                    active
                        ? WatchTheme.accent                   // 品牌橙（激活态）
                        : Color.white.opacity(0.9)            // 默认：白
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: 30)
    }

    private var volumeIcon: String {
        let v = player.volume
        if v <= 0 { return "speaker.slash.fill" }
        if v < 0.4 { return "speaker.fill" }
        if v < 0.75 { return "speaker.wave.1.fill" }
        return "speaker.wave.2.fill"
    }

    // MARK: - 进度条 + 左已用 / 右-剩余 时间

    /// 拖动中的临时进度（0…1）；nil = 未拖动，显示跟随播放器实时位置
    @State private var dragProgress: Double? = nil

    /// 当前应显示的播放位置：拖动中显示拖动目标，松手后回落到播放器实时位置
    private var displayedPosition: TimeInterval {
        if let d = dragProgress, player.duration > 0 { return d * player.duration }
        return player.position
    }

    @ViewBuilder
    private var progressBarAndTimes: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                // 左：MM:SS 已用（拖动中实时预览目标位置）
                Text(formatHMS(displayedPosition))
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(WatchTheme.textTertiary)
                    .monospacedDigit()

                // 进度条：支持点击/拖动 seek 到任意位置（触控热区加高，视觉仍是细条+圆点）
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        // 未用部分底色
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.18))
                            .frame(height: 4)
                        // 已用部分（按比例）
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: geo.size.width * CGFloat(progressValue), height: 4)
                        // 圆形滑块（参考图白圆点）
                        Circle()
                            .fill(Color.white)
                            .frame(width: 8, height: 8)
                            .shadow(color: Color.black.opacity(0.12), radius: 1, x: 0, y: 1)
                            .offset(x: geo.size.width * CGFloat(progressValue) - 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard player.duration > 0 else { return }
                                dragProgress = min(max(Double(value.location.x / geo.size.width), 0), 1)
                            }
                            .onEnded { value in
                                guard player.duration > 0 else { return }
                                let frac = min(max(Double(value.location.x / geo.size.width), 0), 1)
                                dragProgress = nil
                                WKInterfaceDevice.current().play(.click)
                                player.seek(to: frac * player.duration)
                            }
                    )
                }
                .frame(height: 22)

                // 右：-MM:SS 剩余（图：-03:35 负值格式；拖动中跟随预览）
                let remain = max(0, player.duration - displayedPosition)
                Text("-" + formatHMS(remain))
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(WatchTheme.textTertiary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 2)
        }
    }

    private var progressValue: Double {
        // 拖动中优先显示手指位置（seek 完成前 player.position 还是旧值）
        if let d = dragProgress { return d }
        let d = player.duration
        guard d > 0 else { return 0 }
        return min(max(player.position / d, 0), 1)
    }

    // MARK: - 唱片旋转驱动（播放时 15fps，倍速同比例）

    private func startDiscAnimationDriver() {
        stopDiscAnimationDriver()
        guard player.isAudioOnly else { return }
        let fps: TimeInterval = 1.0 / 15.0
        discTimer = Timer.scheduledTimer(withTimeInterval: fps, repeats: true) { _ in
            Task { @MainActor in
                guard player.state == .playing else { return }
                let rate = max(0.25, player.playbackRate)
                discRotation = (discRotation + 3.0 * rate).truncatingRemainder(dividingBy: 360)
            }
        }
    }

    private func stopDiscAnimationDriver() {
        discTimer?.invalidate()
        discTimer = nil
    }

    // MARK: - 数字表冠

    private func handleCrownDelta(_ value: Double) {
        let direction: TimeInterval = value > 0 ? 1 : -1
        let steps = Int(abs(value) / 3)
        if steps > 0 {
            player.seek(by: direction * TimeInterval(steps))
            crownAccumulator = 0
            // 全屏中转动表冠 seek 时亮出控制层（进度反馈）
            if isFullscreen {
                fullscreenControlsVisible = true
                scheduleFullscreenControlsAutohide()
            }
        }
    }

    // MARK: - Lifecycle

    private func startPlayback() {
        print("🎬 [PlayerView] startPlayback BEGIN: file=\(file.fileName), urlExists=\(FileManager.default.fileExists(atPath: file.filePath))")
        // —— 后台播放接管：同一文件仍在后台播放 → 不重新 open，保持连续收听；
        //    若处于暂停态，点击即恢复播放。
        if player.currentFile?.id == file.id,
           player.state == .playing || player.state == .paused {
            print("🎬 [PlayerView] 同一文件正在播放，直接接管 UI（不重新 open）")
            if player.state == .paused {
                player.play()
            }
            return
        }
        // —— 断点钳制：断点已在结尾（≥ 时长-5s 或 ≥95%）视为「已播完」，从头开始。
        //    否则 seek 到结尾会立刻触发 ended → 连播连锁跳过整个列表（死循环真因）。
        //    这也让「媒体库点击已播完的文件」自然表现为重新播放。
        let entry = appModel.history.entry(for: file)
        var resumePos = entry?.position ?? 0
        if let entry, entry.duration > 0,
           resumePos >= entry.duration - 5 || resumePos >= entry.duration * 0.95 {
            print("🎬 [PlayerView] 断点已在结尾（\(resumePos)/\(entry.duration)），重置为 0")
            resumePos = 0
        }
        print("🎬 [PlayerView] resumePos=\(resumePos), will call core.open()")
        // 起播即登记历史（即使播放不足 5s 也能在首页出现）
        appModel.history.record(file: file, position: resumePos, duration: player.duration)
        player.open(file: file, resumeFrom: resumePos)
        // 应用「设置 - 默认倍速」（FLAC fallback 路由倍速固定 1.0，setRate 只存值不生效）
        let defaultRate = settings.defaultPlaybackRate
        if defaultRate != 1.0 {
            player.setRate(defaultRate)
        }
        print("🎬 [PlayerView] startPlayback END, defaultRate=\(defaultRate)")
    }

    private func startPositionPolling() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            Task { @MainActor in saveFinalPosition() }
        }
    }

    private func stopPositionPolling() {
        tickTimer?.invalidate()
        tickTimer = nil
    }
    private func saveFinalPosition() {
        guard file.id == player.currentFile?.id,
              // 自然播完（.ended）的断点已由连播逻辑清零为 0，
              // 这里跳过保存，避免 onDisappear/轮询把结尾位置重新写回
              player.state != .ended,
              let (pos, dur) = player.savePosition() else { return }
        // 用 record（upsert 语义）而非 updatePosition：首次播放的文件没有历史条目，
        // updatePosition 会静默跳过，导致首页「暂无播放记录」永不消失。
        appModel.history.record(file: file, position: pos, duration: dur)
    }

    // MARK: - Formatters

    private func formatHMS(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        let m = (s % 3600) / 60
        let sec = s % 60
        // 参考图: "00:34" / "-03:35" → 两位分钟 + 两位秒
        return String(format: "%02d:%02d", m, sec)
    }
}

// MARK: - 辅助：中心 Toast

private struct CenterToastView: View {
    let icon: String
    let text: String
    var isError: Bool = false

    var body: some View {
        VStack(spacing: 6) {
            if icon == "progress.indicator" {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.2)
            } else {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(isError ? .orange : .white)
            }
            Text(text)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.black.opacity(0.55))
        )
        .padding(.horizontal, 20)
    }
}

// MARK: - Helpers

private extension WatchMediaFile {
    var fileExtension: String {
        (filePath as NSString).pathExtension
    }
}

private extension View {
    func cornerRadius(_ radius: CGFloat, corners: UIRectCorner) -> some View {
        clipShape(RoundedCorner(radius: radius, corners: corners))
    }
}

private struct RoundedCorner: Shape {
    var radius: CGFloat = .infinity
    var corners: UIRectCorner = .allCorners
    func path(in rect: CGRect) -> Path {
        let path = UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(path.cgPath)
    }
}
