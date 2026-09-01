//
//  WatchMediaFileTests.swift
//  VistaPlayer Watch AppTests
//
//  WatchMediaFile 单元测试：
//    - fromFile 扩展名分类（video / audio / flac 兜底组 / unknown）
//    - id 稳定性与区分度
//    - formattedSize 格式
//  用例编号前缀：FUNC-MEDIA-xxx
//

import XCTest
@testable import VistaPlayer_Watch_App

@MainActor
final class WatchMediaFileTests: XCTestCase {

    private var tempURLs: [URL] = []

    override func tearDown() {
        for url in tempURLs { try? FileManager.default.removeItem(at: url) }
        tempURLs = []
        super.tearDown()
    }

    /// 在临时目录创建一个带内容的假文件
    private func makeTempFile(name: String, contents: Data = Data([0x01, 0x02, 0x03])) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("media-test-\(UUID().uuidString)-\(name)")
        FileManager.default.createFile(atPath: url.path, contents: contents)
        tempURLs.append(url)
        return url
    }

    // MARK: - 扩展名分类

    /// FUNC-MEDIA-001：AVPlayer 原生视频扩展名 → .video
    func testFromFileVideoExtensions() {
        for ext in ["mp4", "m4v", "mov", "3gp", "m4b"] {
            let url = makeTempFile(name: "v.\(ext)")
            let file = WatchMediaFile.fromFile(fileURL: url)
            XCTAssertEqual(file?.mediaType, .video, "扩展名 \(ext) 应分类为 video")
        }
    }

    /// FUNC-MEDIA-002：AVPlayer 原生音频扩展名 → .audio
    func testFromFileAudioExtensions() {
        for ext in ["mp3", "m4a", "aac", "wav"] {
            let url = makeTempFile(name: "a.\(ext)")
            let file = WatchMediaFile.fromFile(fileURL: url)
            XCTAssertEqual(file?.mediaType, .audio, "扩展名 \(ext) 应分类为 audio")
        }
    }

    /// FUNC-MEDIA-003：FLAC/OGG 等兜底组 → 源码直接标记为 .audio（非独立类型）。
    /// ⚠️ 行为存疑，待报告确认：flac 被标为 .audio 后 isAVPlayerNative 返回 true，
    /// 但 FLAC 实际走 FLACAudioPlayer（AVAudioEngine）兜底，并非 AVPlayer 原生可播。
    /// 当前以源码为准断言 .audio；模型层的 fallback 区分不在此类型中。
    func testFromFileFlacFallbackGroup() {
        for ext in ["flac", "ogg", "opus", "wma", "ape"] {
            let url = makeTempFile(name: "f.\(ext)")
            let file = WatchMediaFile.fromFile(fileURL: url)
            XCTAssertEqual(file?.mediaType, .audio, "扩展名 \(ext) 应分类为 audio")
        }
    }

    /// FUNC-MEDIA-004：未知扩展名（lrc/txt/nfo 等）→ .unknown
    func testFromFileUnknownExtensions() {
        for ext in ["lrc", "txt", "nfo"] {
            let url = makeTempFile(name: "u.\(ext)")
            let file = WatchMediaFile.fromFile(fileURL: url)
            XCTAssertEqual(file?.mediaType, .unknown, "扩展名 \(ext) 应分类为 unknown")
        }
    }

    /// FUNC-MEDIA-005：扩展名大小写不敏感（源码 lowercased()）
    func testFromFileExtensionCaseInsensitive() {
        let url = makeTempFile(name: "UPPER.MP4")
        XCTAssertEqual(WatchMediaFile.fromFile(fileURL: url)?.mediaType, .video)
    }

    /// FUNC-MEDIA-006：路径不存在时返回 nil
    func testFromFileNonexistentReturnsNil() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("media-test-not-exist-\(UUID().uuidString).mp4")
        XCTAssertNil(WatchMediaFile.fromFile(fileURL: url))
    }

    // MARK: - id

    /// FUNC-MEDIA-007：同一文件（路径/大小/修改时间未变）两次 fromFile 的 id 一致
    func testIDStableForSameFile() {
        let url = makeTempFile(name: "stable.mp3")
        let a = WatchMediaFile.fromFile(fileURL: url)
        let b = WatchMediaFile.fromFile(fileURL: url)
        XCTAssertNotNil(a?.id)
        XCTAssertEqual(a?.id, b?.id)
        XCTAssertEqual(a?.id.count, 16)  // SHA256 hex 前 16 字符
    }

    /// FUNC-MEDIA-008：不同路径或不同内容的文件 id 不同
    func testIDDifferentForDifferentFiles() {
        let urlA = makeTempFile(name: "a.mp3", contents: Data([0x01]))
        let urlB = makeTempFile(name: "b.mp3", contents: Data([0x01]))
        let urlC = makeTempFile(name: "c.mp3", contents: Data([0x01, 0x02, 0x03]))
        let idA = WatchMediaFile.fromFile(fileURL: urlA)!.id
        let idB = WatchMediaFile.fromFile(fileURL: urlB)!.id
        let idC = WatchMediaFile.fromFile(fileURL: urlC)!.id
        XCTAssertNotEqual(idA, idB)  // 不同路径
        XCTAssertNotEqual(idA, idC)  // 不同大小
    }

    // MARK: - formattedSize

    /// FUNC-MEDIA-009：formattedSize 非空且带单位
    func testFormattedSize() {
        let file = WatchMediaFile(id: "x", fileName: "x.mp3", filePath: "/tmp/x.mp3",
                                  fileSize: 2048, mediaType: .audio)
        let s = file.formattedSize
        XCTAssertFalse(s.isEmpty)
        // ByteCountFormatter(.file) 对 2048 输出形如 "2 KB"；单位部分以 B 结尾，断言宽松处理
        XCTAssertTrue(s.contains("KB"), "2048 字节应格式化为 KB 级，实际：\(s)")
    }

    /// FUNC-MEDIA-010：fromFile 读出的 fileSize 与实际写入字节数一致
    func testFromFileSizeMatchesContents() {
        let contents = Data(repeating: 0xAB, count: 1234)
        let url = makeTempFile(name: "size.mp3", contents: contents)
        XCTAssertEqual(WatchMediaFile.fromFile(fileURL: url)?.fileSize, 1234)
    }
}
