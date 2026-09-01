//
//  WatchAppSettingsTests.swift
//  VistaPlayer Watch AppTests
//
//  WatchAppSettings 默认值与 UserDefaults 持久化往返测试。
//
//  注意：WatchAppSettings 内部固定写 UserDefaults.standard（无 suite 注入点），
//  因此本类在 setUp 中保存全部受管 key 的现值并清空，tearDown 中逐一还原，
//  避免污染真实偏好。Keys 枚举是源码私有成员，这里复制 key 字符串（与
//  WatchAppSettings.swift 保持一致，源码改 key 名时此处需同步）。
//
//  行为存疑，待报告确认：
//  - appLanguage 的 didSet 会联动写 AppleLanguages 并调 WatchLocalization.apply()
//    （isa 交换 Bundle.main）。tearDown 已还原 AppleLanguages 并按原语言重新 apply，
//    但进程级 isa 交换一旦发生不可撤销，若其他测试断言 L() 行为需注意执行顺序。
//

import XCTest
@testable import VistaPlayer_Watch_App

@MainActor
final class WatchAppSettingsTests: XCTestCase {

    /// 与 WatchAppSettings.Keys 一一对应（源码私有，此处复制）
    private let managedKeys = [
        "mac_server_host",
        "mac_server_port",
        "auto_cleanup_after_play",
        "storage_quota_gb",
        "default_playback_rate",
        "background_audio_enabled",
        "play_shuffle_enabled",
        "play_loop_mode",
        "ui_app_language",
        "AppleLanguages", // appLanguage didSet 的联动写入
    ]

    /// 仅保存非 nil 现值；nil（key 原本不存在）不录入，tearDown 时对未录入 key 执行 removeObject
    private var savedValues: [String: Any] = [:]
    private var savedLanguageRaw: String?

    override func setUp() {
        super.setUp()
        let d = UserDefaults.standard
        savedLanguageRaw = d.string(forKey: "ui_app_language")
        for key in managedKeys {
            if let value = d.object(forKey: key) {
                savedValues[key] = value
            }
            d.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        let d = UserDefaults.standard
        for key in managedKeys {
            if let value = savedValues[key] {
                d.set(value, forKey: key)
            } else {
                d.removeObject(forKey: key)
            }
        }
        savedValues.removeAll()
        // 还原运行期语言重定向，避免影响同进程其他测试的 L() 查表
        let lang = savedLanguageRaw.flatMap { WatchAppLanguage(rawValue: $0) } ?? .system
        WatchLocalization.apply(lang)
        super.tearDown()
    }

    // MARK: - FUNC-SET-001 全部偏好的默认值

    /// 所有 key 缺省时（setUp 已清空），新实例应读到源码声明的默认值。
    func testDefaultValues() {
        let s = WatchAppSettings()
        XCTAssertEqual(s.macServerHost, "")
        XCTAssertEqual(s.macServerPort, 8000)
        XCTAssertFalse(s.autoCleanupAfterPlay)
        XCTAssertEqual(s.storageQuotaGB, 1.0)
        XCTAssertEqual(s.defaultPlaybackRate, 1.0)
        XCTAssertTrue(s.backgroundAudioEnabled, "后台音频默认开启")
        XCTAssertFalse(s.shuffleEnabled)
        XCTAssertEqual(s.loopMode, .all, "默认列表循环（源码注释：点播后自动连播）")
        XCTAssertEqual(s.appLanguage, .system)
    }

    // MARK: - FUNC-SET-002 macServerURL 拼接规则

    func testMacServerURLComposition() {
        let s = WatchAppSettings()
        XCTAssertNil(s.macServerURL, "host 为空时 URL 应为 nil")

        s.macServerHost = "192.168.1.10"
        XCTAssertEqual(s.macServerURL?.absoluteString, "http://192.168.1.10:8000")

        s.macServerPort = 9000
        XCTAssertEqual(s.macServerURL?.absoluteString, "http://192.168.1.10:9000")
    }

    // MARK: - FUNC-SET-003 defaultPlaybackRate 持久化往返

    func testPlaybackRatePersistenceRoundTrip() {
        let s = WatchAppSettings()
        s.defaultPlaybackRate = 1.5

        let reloaded = WatchAppSettings()
        XCTAssertEqual(reloaded.defaultPlaybackRate, 1.5, "写入后重新构造应读回")

        reloaded.defaultPlaybackRate = 0.5
        XCTAssertEqual(WatchAppSettings().defaultPlaybackRate, 0.5)
    }

    // MARK: - FUNC-SET-004 backgroundAudioEnabled 默认值与往返

    func testBackgroundAudioEnabledPersistenceRoundTrip() {
        XCTAssertTrue(WatchAppSettings().backgroundAudioEnabled)

        let s = WatchAppSettings()
        s.backgroundAudioEnabled = false
        XCTAssertFalse(WatchAppSettings().backgroundAudioEnabled)

        s.backgroundAudioEnabled = true
        XCTAssertTrue(WatchAppSettings().backgroundAudioEnabled)
    }

    // MARK: - FUNC-SET-005 shuffleEnabled / loopMode 往返与非法值回落

    func testShuffleAndLoopModePersistence() {
        let s = WatchAppSettings()
        s.shuffleEnabled = true
        s.loopMode = .one

        let reloaded = WatchAppSettings()
        XCTAssertTrue(reloaded.shuffleEnabled)
        XCTAssertEqual(reloaded.loopMode, .one)

        // 非法 rawValue 应回落默认 .all（init 中 string→WatchLoopMode 双重判空）
        UserDefaults.standard.set("bogus_mode", forKey: "play_loop_mode")
        XCTAssertEqual(WatchAppSettings().loopMode, .all, "非法 loopMode 应回落默认 .all")
    }

    // MARK: - FUNC-SET-006 storageQuotaGB / autoCleanupAfterPlay 往返

    func testStorageQuotaAndAutoCleanupRoundTrip() {
        let s = WatchAppSettings()
        s.storageQuotaGB = 4.5
        s.autoCleanupAfterPlay = true

        let reloaded = WatchAppSettings()
        XCTAssertEqual(reloaded.storageQuotaGB, 4.5)
        XCTAssertTrue(reloaded.autoCleanupAfterPlay)
    }

    // MARK: - FUNC-SET-007 appLanguage 往返与 AppleLanguages 联动

    func testAppLanguagePersistenceAndAppleLanguagesSync() {
        let s = WatchAppSettings()
        s.appLanguage = .englishUS

        // 持久化往返
        XCTAssertEqual(WatchAppSettings().appLanguage, .englishUS)
        // didSet 联动：非 system 语言写 AppleLanguages
        let appleLanguages = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String]
        XCTAssertEqual(appleLanguages, ["en-US"])

        // 切回 .system：AppleLanguages 应被移除（languageCode == nil → removeObject）
        s.appLanguage = .system
        XCTAssertEqual(WatchAppSettings().appLanguage, .system)
        // 注意：object(forKey:) 会命中系统全局域（AppleLanguages 由系统 locale 兜底提供），
        // 只能检查 App 自身持久化域里确实没有覆盖项
        let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
        XCTAssertNil(domain?["AppleLanguages"],
                     ".system 应移除 App 域的 AppleLanguages 覆盖（系统全局域值不算）")
    }
}
