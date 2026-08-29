//
//  WatchAudioSessionManager.swift
//  VistaPlayer Watch App
//
//  AVAudioSession 管理：后台音频 + 中断/路由处理
//  参考 iOS AudioSessionManager — watchOS 适配
//

import Foundation
import AVFoundation
import Combine

final class WatchAudioSessionManager: ObservableObject {
    
    private var cancellables = Set<AnyCancellable>()
    
    @Published var isPlaying: Bool = false
    @Published var wasInterrupted: Bool = false
    
    init() {
        setupObservers()
    }
    
    /// 声明需要后台音频。
    /// ⚠️ watchOS 真机：只设置 category，不要 setActive(true)！
    ///    真机上如果预先 setActive，会导致 AVAudioEngine / AVPlayer 内部重新激活时
    ///    AURemoteIO 返回 `!cat` (561015905)。真正的激活由 engine.start() / AVPlayer.play() 内部完成。
    func activateBackgroundAudio() {
        let session = AVAudioSession.sharedInstance()
        configureCategory(session: session, withDuck: true)
    }

    /// 声明前台音频（仅 category，不主动激活 session）。
    func activateForegroundAudio() {
        let session = AVAudioSession.sharedInstance()
        configureCategory(session: session, withDuck: false)
    }

    /// 所有 category 配置统一入口：只设置分类，永不主动 setActive(true)
    /// ⚠️ watchOS 真机：AVAudioSessionRouteSharingPolicyLongFormAudio 与 .duckOthers 选项
    ///    同时使用会返回 OSStatus -50 (SessionCore: category option(s) not supported …)
    @discardableResult
    private func configureCategory(session: AVAudioSession, withDuck: Bool) -> Bool {
        let options: AVAudioSession.CategoryOptions = withDuck ? [.duckOthers] : []

        // —— 关键：longFormAudio policy 不接受任何 options（包括 .duckOthers/.mixWithOthers）
        //    仅当 withDuck = false 时才尝试 longFormAudio。
        var attempts: [() throws -> Void] = []
        if withDuck {
            attempts = [
                { try session.setCategory(.playback, mode: .default, options: options) },
            ]
        } else {
            attempts = [
                { try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: []) },
                { try session.setCategory(.playback, mode: .default, options: []) },
            ]
        }

        for (i, attempt) in attempts.enumerated() {
            do {
                try attempt()
                NSLog("[WatchAudioSessionManager] category set: \(session.category.rawValue), duck=\(withDuck), attempt=\(i)")
                return true
            } catch {
                NSLog("[WatchAudioSessionManager] category attempt \(i) failed: \(error.localizedDescription)")
            }
        }
        return false
    }

    /// 彻底停止音频（app 进入后台、或用户明确退出播放时调用）。
    /// 真机上仍可调用 setActive(false) 清理，不会影响下一次 engine.start() 的内部激活。
    func deactivate() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            NSLog("[WatchAudioSessionManager] deactivate error: \(error)")
        }
    }
    
    // MARK: - Observers
    
    private func setupObservers() {
        // 中断通知（来电、闹钟等）
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .sink { [weak self] notification in
                guard let self = self,
                      let userInfo = notification.userInfo,
                      let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                    return
                }
                
                switch type {
                case .began:
                    Task { @MainActor in
                        self.wasInterrupted = true
                        NotificationCenter.default.post(name: .vistaPlayerInterruptionBegan, object: nil)
                    }
                case .ended:
                    guard let optionsRaw = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt else { return }
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                    Task { @MainActor in
                        if options.contains(.shouldResume), self.wasInterrupted {
                            self.wasInterrupted = false
                            NotificationCenter.default.post(name: .vistaPlayerInterruptionEnded, object: nil)
                        }
                    }
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)
        
        // 路由变化（耳机拔出）
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .sink { notification in
                guard let userInfo = notification.userInfo,
                      let reasonRaw = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
                    return
                }
                
                switch reason {
                case .oldDeviceUnavailable:
                    // 耳机拔出 → 通知播放器暂停
                    NotificationCenter.default.post(name: .vistaPlayerRouteDisconnected, object: nil)
                default:
                    break
                }
            }
            .store(in: &cancellables)
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let vistaPlayerInterruptionBegan = Notification.Name("vistaPlayerInterruptionBegan")
    static let vistaPlayerInterruptionEnded = Notification.Name("vistaPlayerInterruptionEnded")
    static let vistaPlayerRouteDisconnected = Notification.Name("vistaPlayerRouteDisconnected")
}
