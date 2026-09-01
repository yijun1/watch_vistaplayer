//
//  WatchIntegrityCheckerTests.swift
//  VistaPlayer Watch AppTests
//
//  WatchIntegrityChecker 单元测试：
//  - checkContainerMagic：各容器头/尾 magic bytes 判定（伪样本，临时目录构造）
//  - manifest upsert / loadManifest / removeManifest 往返
//  - quickFingerprint 一致性
//  - verify(file:) 综合判定（intact / corrupted / unknown）
//
//  所有样本文件均在 NSTemporaryDirectory 下的独立临时目录构造，用例结束即删除，
//  不触碰真实 Documents。manifest 跨目录迁移由 WatchStorageManager.organizeDownloadedFile
//  实现（checker 本身不暴露迁移 API），在 WatchStorageManagerTests 中覆盖。
//

import XCTest
@testable import VistaPlayer_Watch_App

@MainActor
final class WatchIntegrityCheckerTests: XCTestCase {

    // MARK: - 测试辅助

    private func makeTempDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("wptest-integrity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func write(_ data: Data, named name: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeEntry(_ name: String, expected: Int64, actual: Int64,
                           fingerprint: String? = nil) -> DownloadManifestEntry {
        DownloadManifestEntry(fileName: name,
                              expectedBytes: expected,
                              actualBytes: actual,
                              sourceURL: "http://192.168.0.2:8000/\(name)",
                              downloadedAt: Date(),
                              etag: "\"etag-\(name)\"",
                              quickFingerprint: fingerprint)
    }

    // MARK: - checkContainerMagic

    /// FUNC-DL-001 伪 mp4（offset 4 处为 ftyp box）→ 通过
    func testContainerMagicFakeMP4Passes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 4 字节 box size + "ftyp" + "isom" + padding（header 需 ≥12 字节）
        var data = Data([0x00, 0x00, 0x00, 0x18])
        data.append(Data("ftypisom".utf8))
        data.append(Data(repeating: 0, count: 16))
        let url = try write(data, named: "fake.mp4", in: dir)

        let result = WatchIntegrityChecker.checkContainerMagic(url: url)
        XCTAssertTrue(result.ok)
        XCTAssertNil(result.reason)
    }

    /// FUNC-DL-002 伪 flac（"fLaC" magic）→ 通过
    func testContainerMagicFakeFLACPasses() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var data = Data("fLaC".utf8)
        data.append(Data(repeating: 0, count: 16))
        let url = try write(data, named: "fake.flac", in: dir)

        let result = WatchIntegrityChecker.checkContainerMagic(url: url)
        XCTAssertTrue(result.ok)
        XCTAssertNil(result.reason)
    }

    /// FUNC-DL-003 未知扩展名（.lrc）→ 放行（ok=true，不视为损坏）
    func testContainerMagicUnknownExtensionPasses() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = try write(Data("[00:01.00]hello".utf8), named: "lyric.lrc", in: dir)
        let result = WatchIntegrityChecker.checkContainerMagic(url: url)
        XCTAssertTrue(result.ok)
        XCTAssertNil(result.reason)
    }

    /// FUNC-DL-004 0 字节媒体文件 → 失败（文件大小为 0）
    func testContainerMagicZeroByteFileFails() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = try write(Data(), named: "empty.mp3", in: dir)
        let result = WatchIntegrityChecker.checkContainerMagic(url: url)
        XCTAssertFalse(result.ok)
        XCTAssertNotNil(result.reason)
    }

    /// FUNC-DL-005 HTML 内容冒充 .mp3（下载到 404 页面的典型场景）→ 失败
    func testContainerMagicHTMLMasqueradingAsMP3Fails() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let html = Data("<!DOCTYPE html><html><body>404 Not Found</body></html>".utf8)
        let url = try write(html, named: "404.mp3", in: dir)
        let result = WatchIntegrityChecker.checkContainerMagic(url: url)
        XCTAssertFalse(result.ok)
        XCTAssertNotNil(result.reason)
    }

    /// FUNC-DL-006 带 ID3 头的 mp3 → 通过
    func testContainerMagicID3MP3Passes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var data = Data("ID3".utf8)
        data.append(Data(repeating: 0, count: 16))
        let url = try write(data, named: "id3.mp3", in: dir)
        XCTAssertTrue(WatchIntegrityChecker.checkContainerMagic(url: url).ok)
    }

    /// FUNC-DL-007 MKV：缺 EBML 头（1A 45 DF A3）→ 失败；补 EBML 头 → 通过
    func testContainerMagicMKVEBML() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bad = try write(Data(repeating: 0x00, count: 16), named: "bad.mkv", in: dir)
        XCTAssertFalse(WatchIntegrityChecker.checkContainerMagic(url: bad).ok)

        var goodData = Data([0x1A, 0x45, 0xDF, 0xA3])
        goodData.append(Data(repeating: 0, count: 16))
        let good = try write(goodData, named: "good.mkv", in: dir)
        XCTAssertTrue(WatchIntegrityChecker.checkContainerMagic(url: good).ok)
    }

    // MARK: - Manifest 往返

    /// FUNC-DL-008 upsert → loadManifest 往返：新增多条、同名覆盖更新
    func testManifestUpsertRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let checker = WatchIntegrityChecker()
        // 空目录读不到 manifest → 空字典
        XCTAssertTrue(checker.loadManifest(for: dir).isEmpty)

        let e1 = makeEntry("a.mp3", expected: 100, actual: 100, fingerprint: "fp-a")
        let e2 = makeEntry("b.mp4", expected: 200, actual: 200)
        checker.upsert(entry: e1, for: dir.appendingPathComponent("a.mp3"))
        checker.upsert(entry: e2, for: dir.appendingPathComponent("b.mp4"))

        var dict = checker.loadManifest(for: dir)
        XCTAssertEqual(dict.count, 2)
        // 经 JSON 编解码往返，Date 可能有精度差，逐字段断言（downloadedAt 用精度比较）
        let a = try XCTUnwrap(dict["a.mp3"])
        XCTAssertEqual(a.fileName, e1.fileName)
        XCTAssertEqual(a.expectedBytes, 100)
        XCTAssertEqual(a.actualBytes, 100)
        XCTAssertEqual(a.sourceURL, "http://192.168.0.2:8000/a.mp3")
        XCTAssertEqual(a.etag, "\"etag-a.mp3\"")
        XCTAssertEqual(a.quickFingerprint, "fp-a")
        XCTAssertEqual(a.downloadedAt.timeIntervalSince1970,
                       e1.downloadedAt.timeIntervalSince1970, accuracy: 0.001)
        let b = try XCTUnwrap(dict["b.mp4"])
        XCTAssertEqual(b.expectedBytes, 200)
        XCTAssertNil(b.quickFingerprint)

        // 同名 upsert → 覆盖更新，总条数不变
        let e1Updated = makeEntry("a.mp3", expected: 999, actual: 999)
        checker.upsert(entry: e1Updated, for: dir.appendingPathComponent("a.mp3"))
        dict = checker.loadManifest(for: dir)
        XCTAssertEqual(dict.count, 2)
        XCTAssertEqual(dict["a.mp3"]?.expectedBytes, 999)
    }

    /// FUNC-DL-009 removeManifest：删除存在的条目；删除不存在的条目幂等无副作用
    func testManifestRemove() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let checker = WatchIntegrityChecker()
        checker.upsert(entry: makeEntry("a.mp3", expected: 1, actual: 1),
                       for: dir.appendingPathComponent("a.mp3"))
        checker.upsert(entry: makeEntry("b.mp4", expected: 2, actual: 2),
                       for: dir.appendingPathComponent("b.mp4"))

        checker.removeManifest(fileName: "a.mp3", from: dir)
        var dict = checker.loadManifest(for: dir)
        XCTAssertNil(dict["a.mp3"])
        XCTAssertNotNil(dict["b.mp4"])

        // 幂等：再删一次不崩溃、不影响其他条目
        checker.removeManifest(fileName: "a.mp3", from: dir)
        checker.removeManifest(fileName: "never-existed.mp3", from: dir)
        dict = checker.loadManifest(for: dir)
        XCTAssertEqual(dict.count, 1)
        XCTAssertNotNil(dict["b.mp4"])
    }

    // MARK: - quickFingerprint

    /// FUNC-DL-010 quickFingerprint：同文件两次一致、24 hex 字符、内容变化指纹变化、文件不存在返回 nil
    func testQuickFingerprint() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 10KB，超过 8KB 阈值，走 header+trailer 双段哈希
        let urlA = try write(Data(repeating: 0x41, count: 10_000), named: "a.bin", in: dir)
        let fp1 = WatchIntegrityChecker.quickFingerprint(of: urlA)
        let fp2 = WatchIntegrityChecker.quickFingerprint(of: urlA)
        XCTAssertNotNil(fp1)
        XCTAssertEqual(fp1, fp2)
        XCTAssertEqual(fp1?.count, 24) // SHA256 hex 前 24 字符

        // 内容不同 → 指纹不同
        let urlB = try write(Data(repeating: 0x42, count: 10_000), named: "b.bin", in: dir)
        XCTAssertNotEqual(WatchIntegrityChecker.quickFingerprint(of: urlB), fp1)

        // 小文件（<4KB，仅 header 段）也能产出稳定指纹
        let urlC = try write(Data(repeating: 0x43, count: 100), named: "c.bin", in: dir)
        XCTAssertEqual(WatchIntegrityChecker.quickFingerprint(of: urlC),
                       WatchIntegrityChecker.quickFingerprint(of: urlC))

        // 文件不存在 → nil
        XCTAssertNil(WatchIntegrityChecker.quickFingerprint(of: dir.appendingPathComponent("nope.bin")))
    }

    // MARK: - verify(file:) 综合判定

    /// FUNC-DL-011 verify：manifest 大小一致 + 指纹匹配 + 容器头合法 → intact
    func testVerifyIntact() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var data = Data("fLaC".utf8)
        data.append(Data(repeating: 0, count: 28))
        let url = try write(data, named: "song.flac", in: dir)
        let size = Int64(data.count)

        let checker = WatchIntegrityChecker()
        checker.upsert(entry: makeEntry("song.flac", expected: size, actual: size,
                                        fingerprint: WatchIntegrityChecker.quickFingerprint(of: url)),
                       for: url)

        let file = WatchMediaFile(id: "v-intact", fileName: "song.flac", filePath: url.path,
                                  fileSize: size, mediaType: .audio)
        let report = checker.verify(file: file)
        XCTAssertEqual(report.status, .intact)
        XCTAssertEqual(report.expectedBytes, size)
        XCTAssertEqual(report.actualBytes, size)
    }

    /// FUNC-DL-012 verify：manifest 记录大小与实际不符 → corrupted
    func testVerifySizeMismatchIsCorrupted() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var data = Data("fLaC".utf8)
        data.append(Data(repeating: 0, count: 28))
        let url = try write(data, named: "song.flac", in: dir)

        let checker = WatchIntegrityChecker()
        checker.upsert(entry: makeEntry("song.flac", expected: Int64(data.count) + 100,
                                        actual: Int64(data.count)),
                       for: url)

        let file = WatchMediaFile(id: "v-corrupt", fileName: "song.flac", filePath: url.path,
                                  fileSize: Int64(data.count), mediaType: .audio)
        let report = checker.verify(file: file)
        XCTAssertEqual(report.status, .corrupted)
        XCTAssertNotNil(report.reason)
    }

    /// FUNC-DL-013 verify：无 manifest 但容器头合法 → unknown（不误导为「完整」）
    func testVerifyNoManifestIsUnknown() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var data = Data("fLaC".utf8)
        data.append(Data(repeating: 0, count: 28))
        let url = try write(data, named: "song.flac", in: dir)

        let checker = WatchIntegrityChecker()
        let file = WatchMediaFile(id: "v-unknown", fileName: "song.flac", filePath: url.path,
                                  fileSize: Int64(data.count), mediaType: .audio)
        let report = checker.verify(file: file)
        XCTAssertEqual(report.status, .unknown)
        XCTAssertNotNil(report.reason) // 「无下载元数据，仅容器头通过」
    }
}
