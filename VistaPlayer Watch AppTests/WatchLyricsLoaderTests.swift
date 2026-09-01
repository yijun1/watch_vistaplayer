//
//  WatchLyricsLoaderTests.swift
//  VistaPlayer Watch AppTests
//
//  WatchLyricsLoader 单元测试：
//    - parse 全矩阵：多时间戳展开 / [offset:±ms] 平移 / 元数据行忽略 / 空文本行丢弃 /
//      按时间排序 / 三种时间精度 / 负时间钳制为 0
//    - load(for:)：同目录命中、大写 .LRC、无歌词返回 []、GB18030 编码回落
//  用例编号前缀：FUNC-LYRICS-xxx
//

import XCTest
@testable import VistaPlayer_Watch_App

@MainActor
final class WatchLyricsLoaderTests: XCTestCase {

    // MARK: - parse 矩阵

    /// FUNC-LYRICS-001：一行多个时间标签展开为多行，文本相同
    func testParseMultiTimestampExpansion() {
        let lines = WatchLyricsLoader.parse("[00:01.00][00:02.50][00:03.00]重复的歌词")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines.map(\.time), [1.0, 2.5, 3.0])
        XCTAssertEqual(Set(lines.map(\.text)), ["重复的歌词"])
    }

    /// FUNC-LYRICS-002：[offset:+ms] 全局正向平移
    func testParsePositiveOffset() {
        let text = "[offset:+500]\n[00:10.00]你好"
        let lines = WatchLyricsLoader.parse(text)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].time, 10.5, accuracy: 0.0001)
    }

    /// FUNC-LYRICS-003：[offset:-ms] 负向平移，结果小于 0 时钳制为 0
    func testParseNegativeOffsetClampToZero() {
        let text = "[offset:-2000]\n[00:01.00]早\n[00:05.00]晚"
        let lines = WatchLyricsLoader.parse(text)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, 0, accuracy: 0.0001)      // 1 - 2 = -1 → 钳制为 0
        XCTAssertEqual(lines[1].time, 3.0, accuracy: 0.0001)
    }

    /// FUNC-LYRICS-004：[ti:]/[ar:]/[al:]/[by:] 等元数据行被忽略
    func testParseMetadataLinesIgnored() {
        let text = """
        [ti:标题]
        [ar:歌手]
        [al:专辑]
        [by:制作者]
        [00:01.00]真正的歌词
        """
        let lines = WatchLyricsLoader.parse(text)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "真正的歌词")
    }

    /// FUNC-LYRICS-005：只有时间标签、无文本的行被丢弃
    func testParseEmptyTextLineDropped() {
        let text = "[00:01.00]\n[00:02.00]   \n[00:03.00]有内容"
        let lines = WatchLyricsLoader.parse(text)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].time, 3.0, accuracy: 0.0001)
    }

    /// FUNC-LYRICS-006：输出按时间升序排序（与输入顺序无关）
    func testParseSortedByTime() {
        let text = "[00:30.00]第三\n[00:10.00]第一\n[00:20.00]第二"
        let lines = WatchLyricsLoader.parse(text)
        XCTAssertEqual(lines.map(\.time), [10.0, 20.0, 30.0])
        XCTAssertEqual(lines.map(\.text), ["第一", "第二", "第三"])
    }

    /// FUNC-LYRICS-007：mm:ss / mm:ss.x / mm:ss.xx / mm:ss.xxx 各种精度均可解析
    func testParseTimestampPrecisions() {
        let text = "[00:10]a\n[00:11.5]b\n[00:12.05]c\n[00:13.005]d"
        let lines = WatchLyricsLoader.parse(text)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].time, 10.0, accuracy: 0.0001)
        XCTAssertEqual(lines[1].time, 11.5, accuracy: 0.0001)
        XCTAssertEqual(lines[2].time, 12.05, accuracy: 0.0001)
        XCTAssertEqual(lines[3].time, 13.005, accuracy: 0.0001)
    }

    /// FUNC-LYRICS-008：无任何时间标签的文本解析为空
    func testParseNoTagsReturnsEmpty() {
        XCTAssertTrue(WatchLyricsLoader.parse("只是一段普通文本\n没有标签").isEmpty)
        XCTAssertTrue(WatchLyricsLoader.parse("").isEmpty)
    }

    // MARK: - load(for:)

    /// 在临时目录造一对唯一命名的 fake.mp3 + .lrc，返回 (file, 清理闭包)
    private func makeTempAudioPair(lrcExtension: String = "lrc") -> (WatchMediaFile, URL, URL) {
        let unique = "lyrics-test-\(UUID().uuidString)"
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let audioURL = dir.appendingPathComponent("\(unique).mp3")
        let lrcURL = dir.appendingPathComponent("\(unique).\(lrcExtension)")
        FileManager.default.createFile(atPath: audioURL.path, contents: Data())
        return (WatchMediaFile(id: unique, fileName: "\(unique).mp3",
                               filePath: audioURL.path, fileSize: 0,
                               mediaType: .audio), audioURL, lrcURL)
    }

    private func cleanup(_ urls: URL...) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    /// FUNC-LYRICS-101：音频同目录的同名 .lrc 命中
    func testLoadSameDirectoryHit() {
        let (file, audioURL, lrcURL) = makeTempAudioPair()
        defer { cleanup(audioURL, lrcURL) }
        try! "[00:01.00]同目录歌词".write(to: lrcURL, atomically: true, encoding: .utf8)

        let lines = WatchLyricsLoader.load(for: file)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "同目录歌词")
        XCTAssertEqual(lines[0].time, 1.0, accuracy: 0.0001)
    }

    /// FUNC-LYRICS-102：大写 .LRC 扩展名同样命中（candidates 含 .lrc 与 .LRC）
    func testLoadUppercaseLRCExtension() {
        let (file, audioURL, lrcURL) = makeTempAudioPair(lrcExtension: "LRC")
        defer { cleanup(audioURL, lrcURL) }
        try! "[00:02.00]大写扩展名".write(to: lrcURL, atomically: true, encoding: .utf8)

        let lines = WatchLyricsLoader.load(for: file)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "大写扩展名")
    }

    /// FUNC-LYRICS-103：同目录无 .lrc 时返回 []。
    /// 注意 load(for:) 还会兜底查真实 Documents/Downloads/Other，
    /// 这里用 UUID 唯一文件名保证兜底目录中不可能撞车。
    func testLoadNoLyricsReturnsEmpty() {
        let (file, audioURL, lrcURL) = makeTempAudioPair()
        defer { cleanup(audioURL) }  // lrc 从未创建
        XCTAssertFalse(FileManager.default.fileExists(atPath: lrcURL.path))
        XCTAssertTrue(WatchLyricsLoader.load(for: file).isEmpty)
    }

    /// FUNC-LYRICS-104：GB18030 编码的 .lrc 能正确解码，中文不乱码
    func testLoadGB18030Encoding() {
        let (file, audioURL, lrcURL) = makeTempAudioPair()
        defer { cleanup(audioURL, lrcURL) }

        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let lrcText = "[00:01.00]中文歌词不乱码"
        let data = lrcText.data(using: gb18030)!
        // 前置条件：写出的数据确实不是合法 UTF-8，否则测试没走到回落分支
        XCTAssertNil(String(data: data, encoding: .utf8))
        try! data.write(to: lrcURL)

        let lines = WatchLyricsLoader.load(for: file)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "中文歌词不乱码")
    }

    /// FUNC-LYRICS-105：UTF-8 编码正常路径
    func testLoadUTF8Encoding() {
        let (file, audioURL, lrcURL) = makeTempAudioPair()
        defer { cleanup(audioURL, lrcURL) }
        try! "[00:01.00]UTF-8 歌词".write(to: lrcURL, atomically: true, encoding: .utf8)

        let lines = WatchLyricsLoader.load(for: file)
        XCTAssertEqual(lines.map(\.text), ["UTF-8 歌词"])
    }
}
