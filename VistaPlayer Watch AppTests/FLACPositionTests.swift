//
//  FLACPositionTests.swift
//  VistaPlayer Watch AppTests
//
//  FLACAudioPlayer 进度精度集成测试。
//  回归背景：旧实现 updatePosition() 把 renderedFrames（chunk 完成累加）与
//  playerNode.playerTime（同一段音频的节点时间轴）相加，导致 position 以约 2 倍速前进。
//  修复后真实位置 = nodeAnchorFrames + playerTime.sampleTime（二者不重叠）。
//
//  样本生成：测试内用 AVAudioFile 现场写正弦波 WAV 到 NSTemporaryDirectory，
//  不依赖任何外部资源文件。
//
//  已知环境风险（行为存疑，待报告确认）：
//  - watchOS 模拟器无真实音频输出，AVAudioEngine 通常仍走时钟；但个别模拟器
//    engine.start() 可能失败 → open() 进入 .error 态。此时用例统一 XCTSkip 保留，
//    若 CI 上大面积 skip 需人工确认真机表现。
//  - state == .ended 依赖 .dataRendered completion 真实触发；模拟器上渲染回调
//    时序可能与真机不同，用例 D 给了 8s 轮询宽限。
//

import XCTest
import AVFoundation
@testable import VistaPlayer_Watch_App

@MainActor
final class FLACPositionTests: XCTestCase {

    /// 每个用例生成的临时 WAV 路径，tearDown 统一清理
    private var tempFiles: [URL] = []

    override func tearDown() {
        for url in tempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        tempFiles.removeAll()
        super.tearDown()
    }

    // MARK: - 样本生成

    /// 生成 seconds 秒、8kHz、单声道、PCM16 的 440Hz 正弦波 WAV。
    /// 直接手写 RIFF 头 + PCM 数据：AVAudioFile 写盘在 watchOS 上有坑
    /// （int16 buffer 直写会在 ExtAudioFile 转换路径 SIGTRAP，已复现），
    /// 手写 WAV 最稳也最直观。AVAudioFile(forReading:) 读取侧无此问题。
    private func makeSineWaveWAV(seconds: Double, sampleRate: Int = 8000) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("flac_position_test_\(UUID().uuidString).wav")
        tempFiles.append(url)

        let frameCount = Int(Double(sampleRate) * seconds)
        var pcm = Data()
        pcm.reserveCapacity(frameCount * 2)
        for i in 0..<frameCount {
            let t = Double(i) / Double(sampleRate)
            let s = Int16(sin(2.0 * .pi * 440.0 * t) * 0.5 * Double(Int16.max))
            var le = s.littleEndian
            pcm.append(Data(bytes: &le, count: 2))
        }

        // RIFF/WAVE 头（PCM16 单声道）
        let byteRate = UInt32(sampleRate * 2)
        let dataSize = UInt32(pcm.count)
        var header = Data()
        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46])             // "RIFF"
        header.append(contentsOf: withUnsafeBytes(of: (36 + dataSize).littleEndian) { Data($0) })
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45])             // "WAVE"
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])             // "fmt "
        header.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })  // PCM
        header.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })  // mono
        header.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: byteRate.littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(2).littleEndian) { Data($0) })  // block align
        header.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian) { Data($0) }) // bits
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61])             // "data"
        header.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Data($0) })

        var all = header
        all.append(pcm)
        try all.write(to: url)
        return url
    }

    /// open 之后若 engine 启动失败（state == .error），跳过本用例而不是误报失败。
    /// 行为存疑，待报告确认：模拟器音频栈是否稳定支持 AVAudioEngine。
    private func openOrSkip(_ player: FLACAudioPlayer, url: URL) throws {
        player.open(url: url)
        if player.state == .error {
            throw XCTSkip("AVAudioEngine 在本环境启动失败（state=.error）：\(player.error ?? "unknown")")
        }
        XCTAssertEqual(player.state, .paused, "open 成功后应进入 paused 待命态")
    }

    // MARK: - FUNC-CORE-001 播放进度速率回归（核心回归用例 A）

    /// 旧实现 position ≈ 2×墙钟，2.0s 时会报 ~4.0s 直接超出上界失败。
    func testPositionAdvancesAtRealTime() async throws {
        let url = try makeSineWaveWAV(seconds: 8.0)
        let player = FLACAudioPlayer()
        defer { player.close() }

        try openOrSkip(player, url: url)
        XCTAssertEqual(player.duration, 8.0, accuracy: 0.05, "8 秒样本 duration 应约为 8.0")

        player.play()
        XCTAssertEqual(player.state, .playing)

        try await Task.sleep(nanoseconds: 2_000_000_000)

        // position 由 0.25s 轮询刷新，允许滞后一个轮询周期 + 调度抖动
        XCTAssertGreaterThanOrEqual(player.position, 1.5,
                                    "position 前进过慢（或轮询未工作）：\(player.position)")
        XCTAssertLessThanOrEqual(player.position, 2.5,
                                 "position 前进过快（疑似 2 倍速回归）：\(player.position)")
        XCTAssertLessThanOrEqual(player.position, player.duration,
                                 "position 不应超过 duration")
    }

    // MARK: - FUNC-CORE-002 seek 后继续播放的进度（用例 B）

    /// seek 重置 nodeAnchorFrames，若锚点未重置则从 4.0 起播仍会叠加旧时间轴。
    func testPositionAfterSeek() async throws {
        let url = try makeSineWaveWAV(seconds: 8.0)
        let player = FLACAudioPlayer()
        defer { player.close() }

        try openOrSkip(player, url: url)
        player.play()
        // 先播 0.5s，确保节点时间轴已经转动过（覆盖锚点未重置的场景）
        try await Task.sleep(nanoseconds: 500_000_000)

        player.seek(to: 4.0)
        // seek 同步写回 position
        XCTAssertEqual(player.position, 4.0, accuracy: 0.05, "seek 后 position 应立即落到目标点")
        XCTAssertEqual(player.state, .playing, "播放中 seek 应保持 playing")

        try await Task.sleep(nanoseconds: 1_500_000_000)

        XCTAssertGreaterThanOrEqual(player.position, 4.8,
                                    "seek 后 position 前进过慢：\(player.position)")
        XCTAssertLessThanOrEqual(player.position, 6.2,
                                 "seek 后 position 前进过快（疑似锚点叠加旧时间轴）：\(player.position)")
        XCTAssertLessThanOrEqual(player.position, player.duration)
    }

    // MARK: - FUNC-CORE-003 暂停后 position 冻结（用例 C）

    func testPositionFrozenAfterPause() async throws {
        let url = try makeSineWaveWAV(seconds: 8.0)
        let player = FLACAudioPlayer()
        defer { player.close() }

        try openOrSkip(player, url: url)
        player.play()
        try await Task.sleep(nanoseconds: 1_000_000_000)

        player.pause()
        XCTAssertEqual(player.state, .paused)
        let frozen = player.position

        try await Task.sleep(nanoseconds: 600_000_000)

        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.position, frozen, accuracy: 0.1,
                       "pause 后 position 不应继续增长：\(frozen) → \(player.position)")
    }

    // MARK: - FUNC-CORE-004 自然播完进入 .ended（用例 D，可选）

    /// 用独立 2 秒样本，避免拖慢套件。
    /// 行为存疑，待报告确认：模拟器上 .dataRendered completion 的触发时序。
    func testNaturalPlaybackEndReachesEndedState() async throws {
        let url = try makeSineWaveWAV(seconds: 2.0)
        let player = FLACAudioPlayer()
        defer { player.close() }

        try openOrSkip(player, url: url)
        XCTAssertEqual(player.duration, 2.0, accuracy: 0.05)

        player.play()

        // 轮询等待 ended：2s 样本给 8s 宽限（模拟器渲染回调可能延迟）
        var waited: TimeInterval = 0
        while player.state != .ended && waited < 8.0 {
            try await Task.sleep(nanoseconds: 200_000_000)
            waited += 0.2
        }

        XCTAssertEqual(player.state, .ended,
                       "2 秒样本应在宽限期内自然播完（实际 state=\(player.state.rawValue)，已等 \(waited)s）")
        // ended 后 position 被钳制在 duration 之内
        XCTAssertLessThanOrEqual(player.position, player.duration)
    }
}
