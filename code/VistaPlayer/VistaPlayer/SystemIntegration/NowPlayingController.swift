import Combine
import MediaPlayer
import PlayerKit

/// 锁屏 / 控制中心集成（§6）：NowPlaying 元信息展示 + 远程指令
/// （播放/暂停/进度/上下集/倍速）。只与 PlayerCore 交互，不碰 mpv。
@MainActor
final class NowPlayingController {

    private let core: PlayerCore
    private var cancellables: Set<AnyCancellable> = []

    /// 上次上报的播放位置与时刻：正常推进由 playbackRate 外推，
    /// 仅 seek 跳变（漂移 >3s）时重刷 nowPlayingInfo，避免高频写入。
    private var lastReportedPosition: TimeInterval = 0
    private var lastReportDate = Date()

    init(core: PlayerCore) {
        self.core = core
        observeInfo()
        registerRemoteCommands()
    }

    /// 关闭播放时清空锁屏信息。
    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    // MARK: - 元信息同步

    private func observeInfo() {
        let info = core.info
        Publishers.CombineLatest4(info.$state, info.$mediaTitle, info.$duration, info.$speed)
            .sink { [weak self] _ in self?.updateNowPlaying() }
            .store(in: &cancellables)

        info.$position
            .sink { [weak self] position in
                guard let self else { return }
                let rate = self.core.info.state == .playing ? self.core.info.speed : 0
                let expected = self.lastReportedPosition
                    + Date().timeIntervalSince(self.lastReportDate) * rate
                if abs(position - expected) > 3 {
                    self.updateNowPlaying()
                }
            }
            .store(in: &cancellables)
    }

    private func updateNowPlaying() {
        let info = core.info
        guard info.state != .idle else {
            clear()
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: info.mediaTitle,
            MPMediaItemPropertyPlaybackDuration: info.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: info.position,
            MPNowPlayingInfoPropertyPlaybackRate: info.state == .playing ? info.speed : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        MPNowPlayingInfoCenter.default().playbackState = info.state == .playing ? .playing : .paused
        lastReportedPosition = info.position
        lastReportDate = Date()
    }

    // MARK: - 远程指令

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            guard let self, self.core.info.state == .paused else { return .commandFailed }
            self.core.togglePause()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.core.info.state == .playing else { return .commandFailed }
            self.core.togglePause()
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.core.togglePause()
            return .success
        }

        center.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, self.core.canPlayNext else { return .commandFailed }
            Task { try? await self.core.playNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            guard let self, self.core.canPlayPrevious else { return .commandFailed }
            Task { try? await self.core.playPrevious() }
            return .success
        }

        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self,
                  let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.core.seek(to: event.positionTime)
            return .success
        }

        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            self?.core.seek(by: 15)
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            self?.core.seek(by: -15)
            return .success
        }

        center.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0]
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let self,
                  let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            self.core.setSpeed(Double(event.playbackRate))
            return .success
        }
    }
}
