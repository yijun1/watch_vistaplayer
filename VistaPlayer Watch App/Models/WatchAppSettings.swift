//
//  WatchAppSettings.swift
//  VistaPlayer Watch App
//
//  App 用户偏好 —— UserDefaults 持久化
//

import Foundation
import Combine

/// 循环模式（off：不循环；all：列表循环；one：单曲循环）
enum WatchLoopMode: String, Codable, CaseIterable {
    case off, all, one
}

final class WatchAppSettings: ObservableObject {
    
    private enum Keys {
        static let macServerHost = "mac_server_host"
        static let macServerPort = "mac_server_port"
        static let autoCleanup = "auto_cleanup_after_play"
        static let storageQuotaGB = "storage_quota_gb"
        static let defaultPlaybackRate = "default_playback_rate"
        static let backgroundAudioEnabled = "background_audio_enabled"
        static let shuffleEnabled = "play_shuffle_enabled"
        static let loopMode = "play_loop_mode"
        static let appLanguage = "ui_app_language"
    }

    private let defaults = UserDefaults.standard

    // MARK: - Mac HTTP Server 配置

    /// Mac Server IP 或 hostname（用户在设置页配置）
    @Published var macServerHost: String {
        didSet { defaults.set(macServerHost, forKey: Keys.macServerHost) }
    }

    /// Mac Server 端口（默认 8000，Python http.server 标准端口）
    @Published var macServerPort: Int {
        didSet { defaults.set(macServerPort, forKey: Keys.macServerPort) }
    }

    /// 完整 Server URL
    var macServerURL: URL? {
        guard !macServerHost.isEmpty else { return nil }
        return URL(string: "http://\(macServerHost):\(macServerPort)")
    }

    // MARK: - 存储策略

    /// 播放完成后自动删除源文件
    @Published var autoCleanupAfterPlay: Bool {
        didSet { defaults.set(autoCleanupAfterPlay, forKey: Keys.autoCleanup) }
    }

    /// 存储配额（GB，默认 1）
    @Published var storageQuotaGB: Double {
        didSet { defaults.set(storageQuotaGB, forKey: Keys.storageQuotaGB) }
    }

    // MARK: - 播放偏好

    /// 默认倍速
    @Published var defaultPlaybackRate: Double {
        didSet { defaults.set(defaultPlaybackRate, forKey: Keys.defaultPlaybackRate) }
    }

    /// 启用后台音频
    @Published var backgroundAudioEnabled: Bool {
        didSet { defaults.set(backgroundAudioEnabled, forKey: Keys.backgroundAudioEnabled) }
    }

    /// 随机播放开关
    @Published var shuffleEnabled: Bool {
        didSet { defaults.set(shuffleEnabled, forKey: Keys.shuffleEnabled) }
    }

    /// 循环模式（off/all/one）
    @Published var loopMode: WatchLoopMode {
        didSet { defaults.set(loopMode.rawValue, forKey: Keys.loopMode) }
    }

    // MARK: - 界面语言

    /// 界面语言（默认跟随系统）。切换时由 WatchRootView 的 .id/.environment 联动整树重建。
    @Published var appLanguage: WatchAppLanguage {
        didSet {
            defaults.set(appLanguage.rawValue, forKey: Keys.appLanguage)
            // 同步 AppleLanguages：下次启动系统层（格式化/未走 L() 的字符串）也生效
            if let code = appLanguage.languageCode {
                defaults.set([code], forKey: "AppleLanguages")
            } else {
                defaults.removeObject(forKey: "AppleLanguages")
            }
            // 运行期查表即时切换（L() 经 ObjC Bundle 通道，已被重定向）
            WatchLocalization.apply(appLanguage)
        }
    }

    // MARK: - 初始化
    
    init() {
        let d = UserDefaults.standard

        self.macServerHost = d.string(forKey: Keys.macServerHost) ?? ""
        self.macServerPort = d.object(forKey: Keys.macServerPort) as? Int ?? 8000
        self.autoCleanupAfterPlay = d.object(forKey: Keys.autoCleanup) as? Bool ?? false
        self.storageQuotaGB = d.object(forKey: Keys.storageQuotaGB) as? Double ?? 1.0
        self.defaultPlaybackRate = d.object(forKey: Keys.defaultPlaybackRate) as? Double ?? 1.0
        self.backgroundAudioEnabled = d.object(forKey: Keys.backgroundAudioEnabled) as? Bool ?? true
        self.shuffleEnabled = d.object(forKey: Keys.shuffleEnabled) as? Bool ?? false
        if let raw = d.string(forKey: Keys.loopMode), let m = WatchLoopMode(rawValue: raw) {
            self.loopMode = m
        } else {
            // 默认列表循环：用户点播任一曲目后，播完自动连播下一首
            // （用户仍可在播放器 ⟲ 按钮切到 关/单曲）
            self.loopMode = .all
        }
        if let raw = d.string(forKey: Keys.appLanguage), let lang = WatchAppLanguage(rawValue: raw) {
            self.appLanguage = lang
        } else {
            self.appLanguage = .system
        }
    }
}
