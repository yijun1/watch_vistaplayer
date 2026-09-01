//
//  WatchStorageManagerTests.swift
//  VistaPlayer Watch AppTests
//
//  WatchStorageManager 单元测试：
//  - downloadsCategoryDir 扩展名 → Audio/Video/Other 映射
//  - organizeDownloadedFile 分类归档（临时目录 → Downloads 子目录、重名处理、manifest 迁移）
//  - listFiles 扫描行为
//
//  ⚠️ 这些 API 直接操作真实 Documents 目录（沙盒内），无法用临时目录完全隔离。
//  所有用例统一使用带随机 runID 的唯一文件名，并在 defer 中删除自己创建的文件
//  及对应 manifest 条目，不触碰任何已有数据。
//

import XCTest
@testable import VistaPlayer_Watch_App

@MainActor
final class WatchStorageManagerTests: XCTestCase {

    private let storage = WatchStorageManager()
    private let fm = FileManager.default
    /// 每个测试实例一个随机前缀，保证文件名唯一、不与他人数据冲突
    private let runID = String(UUID().uuidString.prefix(8))

    /// 独立临时源目录（沙盒外 Downloads 体系之外），用例结束整体删除
    private func makeTempSrcDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("wptest-storage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - downloadsCategoryDir

    /// FUNC-STORAGE-001 扩展名映射：音频→Audio、视频→Video、未知→Other，大小写不敏感
    func testDownloadsCategoryDirMapping() {
        XCTAssertEqual(storage.downloadsCategoryDir(for: "mp3").lastPathComponent, "Audio")
        XCTAssertEqual(storage.downloadsCategoryDir(for: "flac").lastPathComponent, "Audio")
        XCTAssertEqual(storage.downloadsCategoryDir(for: "m4a").lastPathComponent, "Audio")
        XCTAssertEqual(storage.downloadsCategoryDir(for: "mp4").lastPathComponent, "Video")
        XCTAssertEqual(storage.downloadsCategoryDir(for: "mkv").lastPathComponent, "Video")
        XCTAssertEqual(storage.downloadsCategoryDir(for: "MP4").lastPathComponent, "Video") // 大写
        XCTAssertEqual(storage.downloadsCategoryDir(for: "lrc").lastPathComponent, "Other")
        XCTAssertEqual(storage.downloadsCategoryDir(for: "").lastPathComponent, "Other")
        // 目录本身在访问时会被确保创建
        XCTAssertTrue(fm.fileExists(atPath: storage.downloadsAudioDir.path))
        XCTAssertTrue(fm.fileExists(atPath: storage.downloadsVideoDir.path))
        XCTAssertTrue(fm.fileExists(atPath: storage.downloadsOtherDir.path))
    }

    // MARK: - organizeDownloadedFile

    /// FUNC-STORAGE-002 归档：临时目录中的 mp3 → Downloads/Audio，源文件被移走
    func testOrganizeMovesFileIntoCategoryDir() throws {
        let name = "wptest-\(runID)-org.mp3"
        let srcDir = try makeTempSrcDir()
        defer { try? fm.removeItem(at: srcDir) }
        let src = srcDir.appendingPathComponent(name)
        try Data(repeating: 0x55, count: 64).write(to: src)

        var dest = src
        defer { try? fm.removeItem(at: dest) } // dest 在 defer 执行前已被赋值
        dest = storage.organizeDownloadedFile(original: src)

        XCTAssertEqual(dest.lastPathComponent, name)
        XCTAssertEqual(dest.deletingLastPathComponent().lastPathComponent, "Audio")
        XCTAssertTrue(fm.fileExists(atPath: dest.path))
        XCTAssertFalse(fm.fileExists(atPath: src.path)) // 是移动不是复制
    }

    /// FUNC-STORAGE-003 目标目录已有同名文件 → 加序号「name (1).ext」，不覆盖。
    /// 行为存疑，待报告确认：直觉/下载管线注释是「重名覆盖」（WatchFileDownloadManager 落盘
    /// 到 Downloads 根时确实 removeItem 覆盖），但 organizeDownloadedFile 自身对分类目录
    /// 已有同名文件的处理是追加 (1)(2)… 序号，此处断言以源码实际行为为准。
    func testOrganizeRenamesOnConflict() throws {
        let name = "wptest-\(runID)-conflict.mp3"
        // 先在 Audio 目录预埋同名文件
        let existing = storage.downloadsAudioDir.appendingPathComponent(name)
        try Data(repeating: 0x01, count: 16).write(to: existing)
        defer { try? fm.removeItem(at: existing) }

        let srcDir = try makeTempSrcDir()
        defer { try? fm.removeItem(at: srcDir) }
        let src = srcDir.appendingPathComponent(name)
        try Data(repeating: 0x02, count: 16).write(to: src)

        let stem = "wptest-\(runID)-conflict"
        var dest = src
        defer { try? fm.removeItem(at: dest) }
        dest = storage.organizeDownloadedFile(original: src)

        XCTAssertEqual(dest.lastPathComponent, "\(stem) (1).mp3")
        XCTAssertTrue(fm.fileExists(atPath: dest.path))
        // 预埋的旧文件未被覆盖（大小仍是 16 字节内容 0x01 版本）
        let oldData = try Data(contentsOf: existing)
        XCTAssertEqual(oldData, Data(repeating: 0x01, count: 16))
    }

    /// FUNC-STORAGE-004 已在分类子目录（Audio/Video/Other/Played/Tmp）→ 原样返回不移动
    func testOrganizeSkipsAlreadyCategorized() throws {
        let name = "wptest-\(runID)-inplace.mp3"
        let url = storage.downloadsAudioDir.appendingPathComponent(name)
        try Data(repeating: 0x03, count: 16).write(to: url)
        defer { try? fm.removeItem(at: url) }

        let result = storage.organizeDownloadedFile(original: url)
        XCTAssertEqual(result, url)
        XCTAssertTrue(fm.fileExists(atPath: url.path))
    }

    /// FUNC-STORAGE-005 归档时 manifest 跨目录迁移：源目录条目消失，目标目录出现同名条目
    func testOrganizeMigratesManifestEntry() throws {
        let checker = WatchIntegrityChecker(storage: storage)
        let name = "wptest-\(runID)-migrated.mp3"
        let srcDir = try makeTempSrcDir()
        defer { try? fm.removeItem(at: srcDir) }
        let src = srcDir.appendingPathComponent(name)
        try Data(repeating: 0x07, count: 64).write(to: src)

        let entry = DownloadManifestEntry(fileName: name,
                                          expectedBytes: 64,
                                          actualBytes: 64,
                                          sourceURL: "http://192.168.0.2:8000/\(name)",
                                          downloadedAt: Date(),
                                          etag: "\"e-\(runID)\"",
                                          quickFingerprint: "fp-\(runID)")
        checker.upsert(entry: entry, for: src)
        XCTAssertNotNil(checker.loadManifest(for: srcDir)[name])

        var dest = src
        defer {
            try? fm.removeItem(at: dest)
            checker.removeManifest(fileName: dest.lastPathComponent,
                                   from: storage.downloadsAudioDir)
        }
        dest = storage.organizeDownloadedFile(original: src)

        XCTAssertEqual(dest.deletingLastPathComponent().lastPathComponent, "Audio")
        XCTAssertNil(checker.loadManifest(for: srcDir)[name]) // 源目录条目已移除
        let migrated = checker.loadManifest(for: storage.downloadsAudioDir)[dest.lastPathComponent]
        XCTAssertNotNil(migrated)
        XCTAssertEqual(migrated?.expectedBytes, 64)
        XCTAssertEqual(migrated?.etag, "\"e-\(runID)\"")
        XCTAssertEqual(migrated?.quickFingerprint, "fp-\(runID)")
    }

    // MARK: - listFiles

    /// FUNC-STORAGE-006 listFiles：分类目录中的媒体文件被列出且类型正确；
    /// .lrc 等 .unknown 附属文件被过滤（修复后语义：它们不可播放，混进媒体库/播放列表
    /// 会导致点击播放失败、连播误触发秒切熔断；歌词兜底查找不走 listFiles，不受影响）
    func testListFilesFiltersUnknownFiles() throws {
        let mp3Name = "wptest-\(runID)-list.mp3"
        let lrcName = "wptest-\(runID)-list.lrc"
        let mp3URL = storage.downloadsAudioDir.appendingPathComponent(mp3Name)
        let lrcURL = storage.downloadsOtherDir.appendingPathComponent(lrcName)
        try Data(repeating: 0x09, count: 32).write(to: mp3URL)
        try Data("[00:01.00]hi".utf8).write(to: lrcURL)
        defer {
            try? fm.removeItem(at: mp3URL)
            try? fm.removeItem(at: lrcURL)
        }

        let files = storage.listFiles()
        let mp3 = files.first(where: { $0.fileName == mp3Name })
        XCTAssertNotNil(mp3)
        XCTAssertEqual(mp3?.mediaType, .audio)
        XCTAssertEqual(mp3?.filePath, mp3URL.path)

        let lrc = files.first(where: { $0.fileName == lrcName })
        XCTAssertNil(lrc, ".unknown 附属文件（歌词等）不应进入媒体库列表")
    }
}
