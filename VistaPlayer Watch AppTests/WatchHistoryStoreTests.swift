//
//  WatchHistoryStoreTests.swift
//  VistaPlayer Watch AppTests
//
//  WatchHistoryStore 单元测试：
//    - record 的 upsert 语义（新增置顶 / 已存在则原位更新）
//    - entry(for:) / updatePosition / remove 查询与修改
//    - JSON 持久化往返（写盘后重新构造实例读回）
//    - 断点语义（record 原样保存 position，清零不在 Store 层）
//  注意：Store 固定读写真实 Documents/History.json（无注入点），
//  所有用例使用 UUID 唯一 id，tearDown 统一清理，避免污染与相互干扰。
//  用例编号前缀：FUNC-HISTORY-xxx
//

import XCTest
@testable import VistaPlayer_Watch_App

@MainActor
final class WatchHistoryStoreTests: XCTestCase {

    private var store: WatchHistoryStore!
    /// 本用例集写入过的测试条目 id，tearDown 统一清出
    private var testIDs: [String] = []

    override func setUp() {
        super.setUp()
        store = WatchHistoryStore()
        testIDs = []
    }

    override func tearDown() {
        for id in testIDs { store.remove(id: id) }
        store = nil
        super.tearDown()
    }

    /// 构造一个唯一 id 的测试用媒体文件
    private func makeFile(name: String = "song.mp3") -> WatchMediaFile {
        let unique = "history-test-\(UUID().uuidString)"
        testIDs.append(unique)
        return WatchMediaFile(id: unique, fileName: name,
                              filePath: "/tmp/\(unique)/\(name)",
                              fileSize: 100, mediaType: .audio)
    }

    // MARK: - record / upsert

    /// FUNC-HISTORY-001：record 新条目时插入到列表首位
    func testRecordInsertsNewEntryAtFront() {
        let file = makeFile()
        store.record(file: file, position: 12.5, duration: 180)

        let entry = store.entry(for: file)
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.position ?? -1, 12.5, accuracy: 0.0001)
        XCTAssertEqual(entry?.duration ?? -1, 180, accuracy: 0.0001)
        XCTAssertEqual(entry?.fileName, file.fileName)
        XCTAssertEqual(store.entries.first?.id, file.id, "新条目应插入首位")
    }

    /// FUNC-HISTORY-002：record 已存在的 id 时原位更新而非新增（upsert 语义），
    /// 且不会把条目挪到首位（走 entries[idx] = entry 分支）
    func testRecordUpsertsExistingEntry() {
        let fileA = makeFile(name: "a.mp3")
        let fileB = makeFile(name: "b.mp3")
        store.record(file: fileA, position: 10, duration: 100)
        store.record(file: fileB, position: 20, duration: 200)

        let countBefore = store.entries.count
        store.record(file: fileA, position: 42, duration: 100)

        XCTAssertEqual(store.entries.count, countBefore, "同 id 再次 record 不应新增条目")
        let matches = store.entries.filter { $0.id == fileA.id }
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].position, 42, accuracy: 0.0001)
        XCTAssertEqual(store.entries.first?.id, fileB.id, "更新已有条目不应改变顺序")
    }

    /// FUNC-HISTORY-003：entry(for:) 按 file.id 命中；不存在的文件返回 nil
    func testEntryLookup() {
        let file = makeFile()
        XCTAssertNil(store.entry(for: file))
        store.record(file: file, position: 5, duration: 60)
        XCTAssertNotNil(store.entry(for: file))

        let other = WatchMediaFile(id: "history-test-\(UUID().uuidString)",
                                   fileName: "x.mp3", filePath: "/tmp/x.mp3",
                                   fileSize: 1, mediaType: .audio)
        XCTAssertNil(store.entry(for: other))
    }

    /// FUNC-HISTORY-004：updatePosition 原位更新进度与时长
    func testUpdatePosition() {
        let file = makeFile()
        store.record(file: file, position: 0, duration: 100)
        store.updatePosition(id: file.id, position: 55.5, duration: 100)

        let entry = store.entry(for: file)
        XCTAssertEqual(entry?.position ?? -1, 55.5, accuracy: 0.0001)
        XCTAssertEqual(entry?.duration ?? -1, 100, accuracy: 0.0001)
    }

    /// FUNC-HISTORY-005：updatePosition 对不存在的 id 静默不生效（源码无 else 分支）
    func testUpdatePositionNonexistentIsNoOp() {
        let countBefore = store.entries.count
        store.updatePosition(id: "history-test-not-exist-\(UUID().uuidString)",
                             position: 1, duration: 1)
        XCTAssertEqual(store.entries.count, countBefore)
    }

    /// FUNC-HISTORY-006：remove 删除指定条目
    func testRemove() {
        let file = makeFile()
        store.record(file: file, position: 1, duration: 10)
        XCTAssertNotNil(store.entry(for: file))

        store.remove(id: file.id)
        XCTAssertNil(store.entry(for: file))
    }

    // MARK: - 持久化

    /// FUNC-HISTORY-007：持久化往返 —— record 写盘后重新构造实例能读回
    func testPersistenceRoundtrip() {
        let file = makeFile()
        store.record(file: file, position: 33.25, duration: 240)

        let reloaded = WatchHistoryStore()
        let entry = reloaded.entries.first { $0.id == file.id }
        XCTAssertNotNil(entry, "重新构造的 Store 应能从 History.json 读回条目")
        XCTAssertEqual(entry?.position ?? -1, 33.25, accuracy: 0.0001)
        XCTAssertEqual(entry?.duration ?? -1, 240, accuracy: 0.0001)
        XCTAssertEqual(entry?.fileName, file.fileName)
        XCTAssertEqual(entry?.filePath, file.filePath)
    }

    /// FUNC-HISTORY-008：条目上限 100（maxEntries），超出部分从尾部裁剪
    func testMaxEntriesLimit() {
        for i in 0..<105 {
            let file = makeFile(name: "bulk-\(i).mp3")
            store.record(file: file, position: 0, duration: 10)
        }
        XCTAssertLessThanOrEqual(store.entries.count, 100)
        // 最后 record 的条目应在首位（insert at 0）
        XCTAssertEqual(store.entries.first?.id, testIDs.last)
    }

    // MARK: - 断点语义

    /// FUNC-HISTORY-009：record 原样保存 position，不做清零/钳制。
    /// ⚠️ 行为存疑，待报告确认：AGENTS.md 提到「自然播完断点清零、起播断点 ≥95% 钳制为 0」，
    /// 但该语义不在 WatchHistoryStore 层（源码中无任何 clamp/clear 逻辑），
    /// 应位于播放链路（起播/播完处理）。此处以源码为准断言 position 原样落盘。
    func testRecordKeepsPositionAsIs() {
        let file = makeFile()
        store.record(file: file, position: 95.0, duration: 100.0)  // 恰好 95%
        XCTAssertEqual(store.entry(for: file)?.position ?? -1, 95.0, accuracy: 0.0001)

        store.record(file: file, position: 0, duration: 100.0)
        XCTAssertEqual(store.entry(for: file)?.position ?? -1, 0, accuracy: 0.0001)
    }
}
