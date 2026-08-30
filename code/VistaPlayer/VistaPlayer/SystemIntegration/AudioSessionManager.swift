import AVFoundation
import Foundation

/// 音频会话管理（§6 系统集成）：
/// `.playback` 类别支撑后台音频与锁屏控制；处理系统中断（来电/闹钟）与
/// 路由变化（耳机拔出）。全部回调在主线程触发。
@MainActor
final class AudioSessionManager {

    /// 中断开始（来电/闹钟抢占音频）：调用方应暂停播放。
    var onInterruptionBegan: (() -> Void)?
    /// 中断结束；参数为系统建议的 shouldResume。
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?
    /// 输出设备被拔除（耳机断开）：调用方应暂停播放。
    var onRouteDisconnected: (() -> Void)?

    private(set) var isActive = false
    private var observers: [NSObjectProtocol] = []

    /// 进入播放时激活音频会话（§6 后台音频）。
    func activate() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
            isActive = true
        } catch {
            isActive = false
        }
        installObservers()
    }

    /// 关闭播放时归还音频会话。
    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isActive = false
        removeObservers()
    }

    // MARK: - 私有

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default

        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let shouldResume = ((notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? [])
                .contains(.shouldResume)
            Task { @MainActor [weak self] in
                switch type {
                case .began:
                    self?.onInterruptionBegan?()
                case .ended:
                    self?.onInterruptionEnded?(shouldResume)
                @unknown default:
                    break
                }
            }
        }

        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                self?.onRouteDisconnected?()
            }
        }

        observers = [interruption, routeChange]
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers = []
    }
}
