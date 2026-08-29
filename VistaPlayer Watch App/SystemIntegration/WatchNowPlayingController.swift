//
//  WatchNowPlayingController.swift
//  VistaPlayer Watch App
//
//  MPRemoteCommandCenter + MPNowPlayingInfoCenter —— 锁屏/控制中心控制
//  参考 iOS NowPlayingController 模式
//

import Foundation
import MediaPlayer
import Combine
import WatchKit

final class WatchNowPlayingController: ObservableObject {
    
    private let player: WatchPlayerCore
    private let infoCenter = MPNowPlayingInfoCenter.default()
    private let commandCenter = MPRemoteCommandCenter.shared()
    
    private var cancellables = Set<AnyCancellable>()

    /// 切歌回调（由 WatchAppModel 注入，走 playlist 队列语义）
    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?
    
    // MARK: - Init
    
    init(player: WatchPlayerCore) {
        self.player = player
        setupCommands()
        observePlayerState()
    }
    
    // MARK: - Setup
    
    private func setupCommands() {
        // Play
        commandCenter.playCommand.addTarget { [weak self] _ in
            self?.player.play()
            return .success
        }
        
        // Pause
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            self?.player.pause()
            return .success
        }
        
        // Toggle play/pause
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.player.togglePause()
            return .success
        }
        
        // Seek forward 15s
        commandCenter.seekForwardCommand.addTarget { [weak self] _ in
            self?.player.seek(by: 15)
            return .success
        }
        
        // Seek backward 15s
        commandCenter.seekBackwardCommand.addTarget { [weak self] _ in
            self?.player.seek(by: -15)
            return .success
        }
        
        // Skip forward/backward
        commandCenter.skipForwardCommand.addTarget { [weak self] _ in
            self?.player.seek(by: 15)
            return .success
        }

        commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
            self?.player.seek(by: -15)
            return .success
        }

        // Next / Previous track（播放队列切歌，回调由 WatchAppModel 注入）
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            self?.onNextTrack?()
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            self?.onPreviousTrack?()
            return .success
        }
        
        // Change playback rate
        commandCenter.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 1.0, 1.5, 2.0]
        commandCenter.changePlaybackRateCommand.addTarget { [weak self] event in
            if let rate = event as? MPChangePlaybackRateCommandEvent {
                self?.player.setRate(Double(rate.playbackRate))
            }
            return .success
        }
    }
    
    private func observePlayerState() {
        // 监听 state/duration/position 变化，更新 NowPlaying 信息
        Timer.publish(every: 2.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.updateNowPlayingInfo()
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Update
    
    func updateNowPlayingInfo() {
        guard let file = player.currentFile else {
            infoCenter.nowPlayingInfo = nil
            return
        }
        
        var info: [String: Any] = [:]
        
        // 基本信息
        info[MPNowPlayingInfoPropertyAssetURL] = file.url
        info[MPMediaItemPropertyTitle] = file.fileName

        // 专辑封面（锁屏/Now Playing 显示）
        if let art = player.artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: art.size) { _ in art }
        }
        
        // 时长（毫秒）
        if player.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = NSNumber(value: player.duration)
        }
        
        // 当前位置
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = NSNumber(value: player.position)
        
        // 倍速
        info[MPNowPlayingInfoPropertyPlaybackRate] = NSNumber(value: player.playbackRate)
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = NSNumber(value: 1.0)
        
        // 播放状态
        switch player.state {
        case .playing:
            infoCenter.playbackState = .playing
        case .paused, .seeking:
            infoCenter.playbackState = .paused
        case .ended:
            infoCenter.playbackState = .stopped
        default:
            infoCenter.playbackState = .stopped
        }
        
        infoCenter.nowPlayingInfo = info
    }
    
    func clearNowPlayingInfo() {
        infoCenter.nowPlayingInfo = nil
        infoCenter.playbackState = .stopped
    }
}
