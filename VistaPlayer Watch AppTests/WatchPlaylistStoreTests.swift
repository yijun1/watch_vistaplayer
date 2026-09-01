//
//  WatchPlaylistStoreTests.swift
//  VistaPlayer Watch AppTests
//
//  WatchPlaylistStore 单元测试：
//  - beginPlayback / orderedFiles / currentIndex / current 定位语义
//  - advanceToNext / retreatToPrev：顺序、列表循环环绕、单曲循环原地、随机模式
//  - currentIndex 越界钳制、空队列 / 未 attach 边界
//
//  注意：store 的队列重建（rebuildOrderedFiles）内部 guard appModel != nil，
//  未 attach 时队列恒为空、切歌全部 no-op，因此大部分用例必须构造真实
//  WatchAppModel 并 attach（依赖重但可独立构造）。settings 读写 UserDefaults.standard，
//  改动 loopMode/shuffleEnabled 的用例均在 defer 中恢复原值。
//  连播熔断（连续 3 首「秒切」停止连播）实现在 VistaPlayerApp.swift 的
//  WatchAppModel.handlePlaybackEnded（private），不在 store 内，本文件不测。
//

import XCTest
@testable import VistaPlayer_Watch_App

@MainActor
final class WatchPlaylistStoreTests: XCTestCase {

    // MARK: - 测试辅助

    /// 构造假的媒体文件（纯元数据，不落盘；store 只用 fileName/id/mediaType 等字段）
    private func makeFile(_ name: String, _ type: WatchMediaType) -> WatchMediaFile {
        WatchMediaFile(id: "id-\(name)", fileName: name, filePath: "/tmp/\(name)",
                       fileSize: 100, mediaType: type, modifiedAt: Date())
    }

    /// 默认队列：3 音频 + 1 视频，名称排序后顺序固定为 a01,a02,a03,v01
    private func defaultFiles() -> [WatchMediaFile] {
        [makeFile("a01.mp3", .audio),
         makeFile("a02.mp3", .audio),
         makeFile("a03.mp3", .audio),
         makeFile("v01.mp4", .video)]
    }

    /// 构造 appModel + store 并完成 attach；sortOrder 固定为 .name（默认 .date 依赖 mtime，不稳定）。
    /// store 对 appModel 是 weak 引用，调用方必须持有返回的 app 直到测试结束。
    private func makeEnv(files: [WatchMediaFile]) -> (app: WatchAppModel, store: WatchPlaylistStore) {
        let app = WatchAppModel()
        let store = WatchPlaylistStore()
        store.attach(appModel: app)
        store.sortOrder = .name
        app.localFiles = files
        return (app, store)
    }

    /// 记录并恢复 playback 相关设置（它们持久化到 UserDefaults.standard，不能污染其他用例）
    private func savePlaybackSettings(_ app: WatchAppModel) -> (loop: WatchLoopMode, shuffle: Bool) {
        (app.settings.loopMode, app.settings.shuffleEnabled)
    }

    private func restorePlaybackSettings(_ app: WatchAppModel, _ saved: (loop: WatchLoopMode, shuffle: Bool)) {
        app.settings.loopMode = saved.loop
        app.settings.shuffleEnabled = saved.shuffle
    }

    // MARK: - beginPlayback / current / currentIndex

    /// FUNC-PLAYLIST-001 beginPlayback 成功定位：队列按名称排序，currentIndex/current 指向目标文件
    func testBeginPlaybackLocatesFile() {
        let env = makeEnv(files: defaultFiles())
        let target = env.app.localFiles[1] // a02.mp3

        XCTAssertTrue(env.store.beginPlayback(from: target))
        XCTAssertEqual(env.store.orderedFiles.map(\.fileName),
                       ["a01.mp3", "a02.mp3", "a03.mp3", "v01.mp4"])
        XCTAssertEqual(env.store.currentIndex, 1)
        XCTAssertEqual(env.store.current?.fileName, "a02.mp3")
    }

    /// FUNC-PLAYLIST-002 beginPlayback 目标不在指定 filter 中 → 回落 .all 再次定位
    func testBeginPlaybackFallsBackToAllFilter() {
        let env = makeEnv(files: defaultFiles())
        let video = env.app.localFiles[3] // v01.mp4

        // filter=音频 但传入视频文件：源码会先按 .audio 重建找不到，再切回 .all
        XCTAssertTrue(env.store.beginPlayback(from: video, filter: .audio))
        XCTAssertEqual(env.store.filter, .all)
        XCTAssertEqual(env.store.current?.fileName, "v01.mp4")
        XCTAssertEqual(env.store.currentIndex, 3)
    }

    /// FUNC-PLAYLIST-003 beginPlayback 目标文件不在库中 → 返回 false，currentIndex 置 nil
    func testBeginPlaybackWithMissingFileReturnsFalse() {
        let env = makeEnv(files: defaultFiles())
        let stranger = makeFile("ghost.mp3", .audio)

        XCTAssertFalse(env.store.beginPlayback(from: stranger))
        XCTAssertNil(env.store.currentIndex)
        XCTAssertNil(env.store.current)
    }

    // MARK: - 空队列 / 未 attach 边界

    /// FUNC-PLAYLIST-004 未 attach 的 store：队列恒为空，切歌/起播全部安全 no-op；
    /// attach 但库为空时行为相同
    func testEmptyAndUnattachedStoreBoundaries() {
        // 未 attach：rebuildOrderedFiles guard appModel != nil，队列恒为空
        let lone = WatchPlaylistStore()
        XCTAssertTrue(lone.orderedFiles.isEmpty)
        XCTAssertNil(lone.currentIndex)
        XCTAssertNil(lone.current)
        XCTAssertFalse(lone.beginPlayback(from: makeFile("a01.mp3", .audio)))
        XCTAssertNil(lone.advanceToNext())
        XCTAssertNil(lone.retreatToPrev())

        // attach 但 localFiles 为空
        let env = makeEnv(files: [])
        XCTAssertFalse(env.store.beginPlayback(from: makeFile("a01.mp3", .audio)))
        XCTAssertNil(env.store.advanceToNext())
        XCTAssertNil(env.store.retreatToPrev())
        XCTAssertNil(env.store.current)
    }

    // MARK: - advanceToNext

    /// FUNC-PLAYLIST-005 顺序推进（loop.off）：逐首后移直到队尾
    func testAdvanceSequentialLoopOff() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false
        env.app.settings.loopMode = .off

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[0]))
        XCTAssertEqual(env.store.advanceToNext()?.fileName, "a02.mp3")
        XCTAssertEqual(env.store.advanceToNext()?.fileName, "a03.mp3")
        XCTAssertEqual(env.store.advanceToNext()?.fileName, "v01.mp4")
        XCTAssertEqual(env.store.currentIndex, 3)
    }

    /// FUNC-PLAYLIST-006 loop.off 越过尾部 → 返回 nil，且 currentIndex 停在尾部（保持 3）。
    /// （修复后语义：此前实现会把 currentIndex 置 nil，下一次 advance 从 .none 分支绕回
    ///  第 0 首，违背 loop.off「播完即停」；现与注释一致——停在尾部并 return nil）
    func testAdvanceLoopOffStopsAtEnd() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false
        env.app.settings.loopMode = .off

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[3])) // v01 队尾
        XCTAssertNil(env.store.advanceToNext())
        XCTAssertEqual(env.store.currentIndex, 3, "loop.off 到队尾后索引应停在尾部，不应清空")
        XCTAssertEqual(env.store.current?.fileName, "v01.mp4")
        // 再次 advance 仍应返回 nil（不从 (.none) 分支绕回队首）
        XCTAssertNil(env.store.advanceToNext())
        XCTAssertEqual(env.store.currentIndex, 3)
    }

    /// FUNC-PLAYLIST-007 loop.all 列表循环：最后一首 → 环绕回第一首
    func testAdvanceLoopAllWrapsAround() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false
        env.app.settings.loopMode = .all

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[3])) // 队尾
        XCTAssertEqual(env.store.advanceToNext()?.fileName, "a01.mp3")
        XCTAssertEqual(env.store.currentIndex, 0)
    }

    /// FUNC-PLAYLIST-008 loop.one 单曲循环：不切索引，返回当前文件（由外层 seek:0 重播）
    func testAdvanceLoopOneStaysInPlace() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false
        env.app.settings.loopMode = .one

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[1])) // a02
        let returned = env.store.advanceToNext()
        XCTAssertEqual(returned?.fileName, "a02.mp3")
        XCTAssertEqual(env.store.currentIndex, 1)
        // 再调一次仍然原地
        XCTAssertEqual(env.store.advanceToNext()?.fileName, "a02.mp3")
        XCTAssertEqual(env.store.currentIndex, 1)
    }

    /// FUNC-PLAYLIST-009 随机模式：多次推进都不会选回当前文件，索引始终有效
    func testAdvanceShuffleNeverPicksCurrent() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = true
        env.app.settings.loopMode = .off // shuffle 分支优先于 loop 处理

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[0]))
        for _ in 0..<10 {
            let prevIndex = env.store.currentIndex
            let returned = env.store.advanceToNext()
            XCTAssertNotNil(returned)
            XCTAssertEqual(returned?.id, env.store.current?.id)
            XCTAssertNotEqual(env.store.currentIndex, prevIndex)
            XCTAssertTrue(env.store.orderedFiles.indices.contains(env.store.currentIndex ?? -1))
        }
    }

    // MARK: - retreatToPrev

    /// FUNC-PLAYLIST-010 顺序回退（loop.off）：逐首前移；到首部后停在 0 且仍返回当前文件。
    /// 注：与 advanceToNext 越尾返回 nil 不对称 —— retreat 越首时 prevIdx = max(cur-1, 0)，
    /// 永远返回非 nil（以源码实际行为为准）。
    func testRetreatSequentialLoopOff() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false
        env.app.settings.loopMode = .off

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[1])) // a02
        XCTAssertEqual(env.store.retreatToPrev()?.fileName, "a01.mp3")
        XCTAssertEqual(env.store.currentIndex, 0)
        // 已到首部：再退仍在 0（不环绕、不返回 nil）
        XCTAssertEqual(env.store.retreatToPrev()?.fileName, "a01.mp3")
        XCTAssertEqual(env.store.currentIndex, 0)
    }

    /// FUNC-PLAYLIST-011 loop.all 回退环绕：第一首 → 队尾
    func testRetreatLoopAllWrapsToTail() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false
        env.app.settings.loopMode = .all

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[0])) // 首部
        XCTAssertEqual(env.store.retreatToPrev()?.fileName, "v01.mp4")
        XCTAssertEqual(env.store.currentIndex, 3)
    }

    /// FUNC-PLAYLIST-012 loop.one 回退原地重播
    func testRetreatLoopOneStaysInPlace() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false
        env.app.settings.loopMode = .one

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[2])) // a03
        XCTAssertEqual(env.store.retreatToPrev()?.fileName, "a03.mp3")
        XCTAssertEqual(env.store.currentIndex, 2)
    }

    /// FUNC-PLAYLIST-013 随机模式回退：不会选回当前文件
    func testRetreatShuffleNeverPicksCurrent() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = true
        env.app.settings.loopMode = .off

        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[0]))
        for _ in 0..<10 {
            let prevIndex = env.store.currentIndex
            let returned = env.store.retreatToPrev()
            XCTAssertNotNil(returned)
            XCTAssertNotEqual(env.store.currentIndex, prevIndex)
            XCTAssertTrue(env.store.orderedFiles.indices.contains(env.store.currentIndex ?? -1))
        }
    }

    // MARK: - currentIndex 越界钳制

    /// FUNC-PLAYLIST-014 filter 收窄导致 currentIndex 越界 → 钳制到最接近的有效位置
    func testCurrentIndexClampedWhenQueueShrinks() {
        let env = makeEnv(files: defaultFiles())
        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[3])) // v01, index 3
        XCTAssertEqual(env.store.currentIndex, 3)

        // 切到音频过滤 → 队列缩为 3 条，旧索引 3 越界 → min(3, count-1) = 2
        env.store.filter = .audio
        XCTAssertEqual(env.store.orderedFiles.count, 3)
        XCTAssertEqual(env.store.currentIndex, 2)
        XCTAssertEqual(env.store.current?.fileName, "a03.mp3")
    }

    // MARK: - sync(to:)

    /// FUNC-PLAYLIST-015 sync(to:) 对齐索引；filter 不匹配时同样回落 .all
    func testSyncToFile() {
        let env = makeEnv(files: defaultFiles())
        env.store.sync(to: env.app.localFiles[3]) // v01
        XCTAssertEqual(env.store.currentIndex, 3)
        XCTAssertEqual(env.store.current?.fileName, "v01.mp4")

        // filter 不匹配（音频 filter 同步视频文件）→ 回落 .all 定位
        env.store.sync(to: env.app.localFiles[3], filter: .audio)
        XCTAssertEqual(env.store.filter, .all)
        XCTAssertEqual(env.store.current?.fileName, "v01.mp4")
    }

    /// FUNC-PLAYLIST-016 loop.off 越尾后索引「停在尾部」（修复后语义：不再置 nil），
    /// 且不会绕回队首；切到 loop.all 后再 ⏭ 从尾部正常环绕到第 0 首
    func testAdvanceLoopOffStaysAtTailAfterEnd() {
        let env = makeEnv(files: defaultFiles())
        let saved = savePlaybackSettings(env.app)
        defer { restorePlaybackSettings(env.app, saved) }
        env.app.settings.shuffleEnabled = false

        env.app.settings.loopMode = .off
        XCTAssertTrue(env.store.beginPlayback(from: env.app.localFiles[3])) // 队尾
        XCTAssertNil(env.store.advanceToNext()) // 越尾 → 返回 nil 让调用方停止
        XCTAssertEqual(env.store.currentIndex, 3, "loop.off 越尾应停在尾部，不得清空索引")
        XCTAssertEqual(env.store.current?.fileName, "v01.mp4")

        // 再点一次 ⏭ 仍是 nil（停在尾部），不会绕回第 0 首
        XCTAssertNil(env.store.advanceToNext())
        XCTAssertEqual(env.store.currentIndex, 3)

        // 切到 loop.all 后 ⏭ 从尾部环绕回第 0 首
        env.app.settings.loopMode = .all
        XCTAssertEqual(env.store.advanceToNext()?.fileName, "a01.mp3")
        XCTAssertEqual(env.store.currentIndex, 0)
    }
}
