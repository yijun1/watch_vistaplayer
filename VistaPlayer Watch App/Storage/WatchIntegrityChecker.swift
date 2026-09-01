//
//  WatchIntegrityChecker.swift
//  VistaPlayer Watch App
//
//  下载文件完整性校验：
//    1. 元数据（Manifest）对比：实际磁盘大小 vs 下载时记录的 Content-Length
//    2. 容器轻量验证：音视频文件 header / trailer magic bytes
//    3. 扫描结果缓存，供 UI 展示
//

import Foundation
import CryptoKit
import Combine

// MARK: - 校验结果

enum WatchFileIntegrityStatus: String, Codable, Hashable {
    /// 完整：元数据存在、大小一致、容器头合法（若可检查）
    case intact
    /// 未知：无 manifest 元数据（可能是旧版本下载/手动导入），无法判定
    case unknown
    /// 损坏：大小不匹配 / 容器头错误 / 文件不存在
    case corrupted
}

struct WatchFileIntegrityReport: Hashable, Codable {
    /// 对应 WatchMediaFile.id
    let fileID: String
    let status: WatchFileIntegrityStatus
    /// 期望字节数（从 manifest / Content-Length）；-1 表示未知
    let expectedBytes: Int64
    /// 实际字节数；-1 表示文件不存在
    let actualBytes: Int64
    /// 人为可读的原因
    let reason: String?
    /// 校验时间
    let checkedAt: Date

    var shortLabel: String {
        switch status {
        case .intact:    return L("完整")
        case .unknown:   return L("未知")
        case .corrupted: return L("损坏")
        }
    }
}

// MARK: - Manifest 条目

struct DownloadManifestEntry: Codable, Hashable {
    /// 文件名（在目录下相对名，含扩展名）
    let fileName: String
    /// 服务端 Content-Length；-1 表示服务器没给（chunked/unknown）
    let expectedBytes: Int64
    /// 下载完成时实际落盘字节数（URLSession 结束时写一次）
    let actualBytes: Int64
    /// 源 URL（绝对 URL 字符串）
    let sourceURL: String?
    /// 下载完成时刻
    let downloadedAt: Date
    /// 下载时服务端返回的 ETag（可选）
    let etag: String?
    /// 下载完成时计算的"头+尾 magic"快速校验指纹（可选）
    let quickFingerprint: String?
}

// MARK: - 校验器

final class WatchIntegrityChecker {

    private let fm = FileManager.default
    private let storage: WatchStorageManager

    // 所有已知媒体扩展名（视频 + 音频）
    private static let mediaExtensions: Set<String> = [
        "mp4","m4v","mov","m3u8","mpg","mpeg","avi","wmv","flv","webm","ts","m2ts","mkv","vob","3gp",
        "mp3","flac","wav","m4a","aac","ogg","opus","wma","ape","mka","oga","m4b"
    ]

    init(storage: WatchStorageManager = WatchStorageManager()) {
        self.storage = storage
    }

    // MARK: - Manifest 路径

    private func manifestURL(for directory: URL) -> URL {
        return directory.appendingPathComponent(".vistaplayer_manifest.json")
    }

    func loadManifest(for directory: URL) -> [String: DownloadManifestEntry] {
        let url = manifestURL(for: directory)
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return [:] }
        do {
            let decoder = JSONDecoder()
            let arr = try decoder.decode([DownloadManifestEntry].self, from: data)
            // key 为 fileName
            var dict: [String: DownloadManifestEntry] = [:]
            for e in arr { dict[e.fileName] = e }
            return dict
        } catch {
            print("⚠️ [Integrity] 读取 manifest 失败 \(directory.lastPathComponent): \(error)")
            return [:]
        }
    }

    func saveManifest(_ entries: [DownloadManifestEntry], for directory: URL) {
        let url = manifestURL(for: directory)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(entries)
            try data.write(to: url, options: [.atomic])
        } catch {
            print("⚠️ [Integrity] 写入 manifest 失败: \(error)")
        }
    }

    /// 追加/更新单个 manifest 条目
    func upsert(entry: DownloadManifestEntry, for fileURL: URL) {
        let dir = fileURL.deletingLastPathComponent()
        var dict = loadManifest(for: dir)
        dict[entry.fileName] = entry
        saveManifest(Array(dict.values), for: dir)
    }

    /// 删除 manifest 中某个条目（当文件被删除时调用）
    func removeManifest(fileName: String, from directory: URL) {
        var dict = loadManifest(for: directory)
        guard dict.removeValue(forKey: fileName) != nil else { return }
        saveManifest(Array(dict.values), for: directory)
    }

    // MARK: - 快速校验指纹 (4KB header + 4KB trailer SHA256 前 12 个 hex)
    // 只用于"再次启动时"判断文件是否被外部改写，不是强校验。

    static func quickFingerprint(of url: URL) -> String? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return nil }
        let headerLen = min(size, 4 * 1024)
        let trailerOffset: UInt64 = (size >= 8 * 1024) ? (size - 4 * 1024) : headerLen
        let trailerLen = min(size >= 8 * 1024 ? 4 * 1024 : size, 4 * 1024)
        do {
            let fh = try FileHandle(forReadingFrom: url)
            defer { try? fh.close() }

            var hasher = SHA256()
            if headerLen > 0 {
                let head = fh.readData(ofLength: Int(headerLen))
                hasher.update(data: head)
            }
            if trailerLen > 0, trailerOffset != headerLen {
                if #available(watchOS 10.0, *) {
                    try fh.seek(toOffset: trailerOffset)
                } else {
                    fh.seek(toFileOffset: trailerOffset)
                }
                let tail = fh.readData(ofLength: Int(trailerLen))
                hasher.update(data: tail)
            }
            let digest = hasher.finalize()
            return digest.map { String(format: "%02x", $0) }.joined().prefix(24).description
        } catch {
            return nil
        }
    }

    // MARK: - 容器头/尾 magic bytes 快速检查（拒绝明显截断/错误扩展名）

    static func checkContainerMagic(url: URL) -> (ok: Bool, reason: String?) {
        let ext = url.pathExtension.lowercased()
        guard mediaExtensions.contains(ext) else {
            return (true, nil)  // 未知扩展名 → 跳过，不视为损坏
        }
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else {
            return (false, L("无法读取文件大小"))
        }
        guard size > 0 else { return (false, L("文件大小为 0")) }

        do {
            let fh = try FileHandle(forReadingFrom: url)
            defer { try? fh.close() }

            // 最小需要读取的字节数（header）
            let headerLen = min(Int(size), 32)
            let header = fh.readData(ofLength: headerLen)
            guard !header.isEmpty else { return (false, L("header 读空")) }

            switch ext {
            // —— MP4 系 ——
            case "mp4","m4v","m4a","m4b","3gp","mov":
                // ftyp box at offset 4 (bytes 4..8): "ftyp"
                if header.count < 12 { return (false, L("容器太小，缺少 ftyp 头")) }
                let ftyp = header.subdata(in: 4..<8)
                if ftyp != Data([0x66, 0x74, 0x79, 0x70]) {
                    // mov 允许 "wide" (77 69 64 65) + mdat 在前，简化处理：只要出现 ftyp somewhere 前 64B
                    let searchLen = min(Int(size), 64)
                    let wide = header.subdata(in: 4..<8)
                    if wide == Data([0x77, 0x69, 0x64, 0x65]) { /* OK wide*/ }
                    else if searchLen >= 64,
                            let longer = try? Data(contentsOf: url, options: .alwaysMapped).prefix(64),
                            longer.range(of: Data([0x66,0x74,0x79,0x70])) == nil {
                        return (false, L("未找到 ftyp box（不是有效 mp4/m4a/mov 容器）"))
                    }
                }
                return (true, nil)

            // —— MKV / WebM (EBML header: 1A 45 DF A3) ——
            case "mkv","webm","mka":
                if header.prefix(4) != Data([0x1A, 0x45, 0xDF, 0xA3]) {
                    return (false, L("缺少 EBML 头（不是有效 MKV/WebM 容器）"))
                }
                return (true, nil)

            // —— MP3 —— ID3 or sync word FF FB / FF F3 / FF F2
            case "mp3":
                if header.prefix(3) == Data([0x49, 0x44, 0x33]) { return (true, nil) } // ID3
                let b0 = header[0], b1 = header[1]
                if b0 == 0xFF && (b1 & 0xE0) == 0xE0 && (b1 & 0x18) != 0 && (b1 & 0x06) != 0x06 {
                    return (true, nil)
                }
                return (false, L("不是有效的 MP3：无 ID3 头也无 MPEG 帧同步字"))

            // —— WAV —— RIFF + WAVE
            case "wav":
                if header.count < 12 { return (false, L("WAV 文件太小")) }
                let riff = header.prefix(4)
                let wave = header.subdata(in: 8..<12)
                if riff != Data([0x52,0x49,0x46,0x46]) || wave != Data([0x57,0x41,0x56,0x45]) {
                    return (false, L("不是有效的 RIFF/WAVE 容器"))
                }
                return (true, nil)

            // —— FLAC —— "fLaC" magic
            case "flac":
                if header.prefix(4) != Data([0x66,0x4C,0x61,0x43]) {
                    return (false, L("缺少 fLaC 头"))
                }
                return (true, nil)

            // —— AAC —— ADTS sync: FFF (12 bits of 1) + profile etc.
            case "aac":
                let b0 = header[0], b1 = header[1]
                if b0 == 0xFF && (b1 & 0xF0) == 0xF0 {
                    return (true, nil)
                }
                return (false, L("缺少 ADTS 同步头（不是有效 AAC ADTS）"))

            // —— OGG / OGA / OPUS —— "OggS" page header
            case "ogg","oga","opus":
                if header.prefix(4) != Data([0x4F,0x67,0x67,0x53]) {
                    return (false, L("缺少 OggS 头"))
                }
                return (true, nil)

            // —— WMA / ASF —— ASF GUID 开头 (30 26 B2 75 ...)
            case "wma","wmv":
                if header.prefix(4) != Data([0x30, 0x26, 0xB2, 0x75]) {
                    return (false, L("缺少 ASF GUID 头"))
                }
                return (true, nil)

            // —— APE (Monkey's Audio) —— "MAC "
            case "ape":
                if header.prefix(4) != Data([0x4D,0x41,0x43,0x20]) {
                    return (false, L("缺少 MAC 头"))
                }
                return (true, nil)

            // —— TS / M2TS —— sync byte 0x47 每 188 (ts) 或 192 (m2ts w/ timecode)
            case "ts","m2ts":
                if header[0] != 0x47 {
                    return (false, L("TS 首字节非 0x47 同步字节"))
                }
                return (true, nil)

            // —— VOB —— MPEG PS 起始 pack header: 00 00 01 BA
            case "vob","mpg","mpeg":
                if header.prefix(4) == Data([0x00,0x00,0x01,0xBA]) ||
                   header.prefix(4) == Data([0x00,0x00,0x01,0xB3]) {
                    return (true, nil)
                }
                return (false, L("不是有效的 MPEG-PS / VOB 起始码"))

            // —— AVI —— RIFF + AVI
            case "avi":
                if header.count < 12 { return (false, L("AVI 太小")) }
                let riff = header.prefix(4)
                let avi  = header.subdata(in: 8..<12)
                if riff != Data([0x52,0x49,0x46,0x46]) || avi != Data([0x41,0x56,0x49,0x20]) {
                    return (false, L("不是有效 RIFF/AVI 容器"))
                }
                return (true, nil)

            // —— M3U8 (UTF-8 text starting with #EXTM3U) ——
            case "m3u8":
                if header.count < 7 { return (false, L("M3U8 太小")) }
                let head7 = header.prefix(7)
                if String(data: head7, encoding: .utf8) == "#EXTM3U" {
                    return (true, nil)
                }
                // 允许 BOM
                if header.count >= 10, header.prefix(3) == Data([0xEF,0xBB,0xBF]) {
                    let withoutBOM = header.subdata(in: 3..<10)
                    if String(data: withoutBOM, encoding: .utf8) == "#EXTM3U" { return (true, nil) }
                }
                return (false, L("缺少 #EXTM3U 头"))

            default:
                return (true, nil)
            }
        } catch {
            return (false, String(format: L("打开文件失败: %@"), error.localizedDescription))
        }
    }

    // MARK: - 综合校验

    /// 校验单个文件（线程安全，无 UI 依赖）
    func verify(file: WatchMediaFile) -> WatchFileIntegrityReport {
        let url = URL(fileURLWithPath: file.filePath)
        let dir = url.deletingLastPathComponent()
        let manifest = loadManifest(for: dir)[file.fileName]

        let exists = fm.fileExists(atPath: url.path)
        guard exists else {
            return WatchFileIntegrityReport(
                fileID: file.id,
                status: .corrupted,
                expectedBytes: manifest?.expectedBytes ?? -1,
                actualBytes: -1,
                reason: L("文件不存在"),
                checkedAt: Date()
            )
        }

        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let actualSize = Int64((attrs?[.size] as? NSNumber)?.uint64Value ?? UInt64(bitPattern: -1))

        // 1. 大小对比
        var status: WatchFileIntegrityStatus = .unknown
        var reason: String? = nil

        if let m = manifest {
            if m.expectedBytes > 0, actualSize != m.expectedBytes {
                status = .corrupted
                reason = String(format: L("大小不匹配: 期望 %@, 实际 %@"), ByteCountFormatter.string(fromByteCount: m.expectedBytes, countStyle: .file), ByteCountFormatter.string(fromByteCount: actualSize, countStyle: .file))
            } else if m.actualBytes > 0, actualSize != m.actualBytes {
                status = .corrupted
                reason = String(format: L("文件被改写: 记录 %lldB vs 当前 %lldB"), m.actualBytes, actualSize)
            } else {
                status = .intact
            }
            // 2. fingerprint 对比
            if status == .intact, let expectedFP = m.quickFingerprint {
                let actualFP = Self.quickFingerprint(of: url)
                if actualFP != expectedFP {
                    status = .corrupted
                    reason = L("文件指纹变化（可能被改写或部分损坏）")
                }
            }
        }

        // 3. 容器头检查（如果尚未判定损坏）
        if status != .corrupted {
            let (magicOK, why) = Self.checkContainerMagic(url: url)
            if !magicOK {
                status = .corrupted
                reason = why ?? L("容器头校验失败")
            } else if status == .unknown {
                // 没有 manifest，但容器头合法 → 仍然显示 "unknown"，不误导为 "完整"
                status = .unknown
                if reason == nil { reason = L("无下载元数据，仅容器头通过") }
            }
        }

        let expected = manifest?.expectedBytes ?? manifest?.actualBytes ?? -1
        return WatchFileIntegrityReport(
            fileID: file.id,
            status: status,
            expectedBytes: expected,
            actualBytes: actualSize,
            reason: reason,
            checkedAt: Date()
        )
    }

    /// 校验一批文件，返回 fileID → Report
    func verifyAll(files: [WatchMediaFile]) -> [String: WatchFileIntegrityReport] {
        var out: [String: WatchFileIntegrityReport] = [:]
        for f in files {
            let r = verify(file: f)
            out[f.id] = r
            switch r.status {
            case .intact:
                print("✅ [Integrity] 完整: \(f.fileName) (\(ByteCountFormatter.string(fromByteCount: r.actualBytes, countStyle: .file)))")
            case .unknown:
                print("ℹ️ [Integrity] 未知: \(f.fileName) — \(r.reason ?? "无 manifest")")
            case .corrupted:
                print("⚠️ [Integrity] 损坏: \(f.fileName) — \(r.reason ?? "原因未知")")
            }
        }
        return out
    }
}
