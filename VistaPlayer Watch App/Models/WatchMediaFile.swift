//
//  WatchMediaFile.swift
//  VistaPlayer Watch App
//
//  本地媒体文件模型
//

import Foundation
import CryptoKit

/// 媒体文件类型
enum WatchMediaType: String, Codable {
    case video
    case audio
    case directory
    case unknown
    
    /// AVPlayer 能否直接播放
    var isAVPlayerNative: Bool {
        switch self {
        case .video, .audio: return true
        case .directory, .unknown: return false
        }
    }
}

/// 单个媒体文件
struct WatchMediaFile: Identifiable, Hashable, Codable {
    /// 唯一 ID（文件路径的哈希）
    let id: String
    
    /// 文件名
    let fileName: String
    
    /// 完整路径（Documents/Played/<fileName>）
    let filePath: String
    
    /// URL 快捷方式
    var url: URL {
        URL(fileURLWithPath: filePath)
    }
    
    /// 文件大小（字节）
    let fileSize: Int64
    
    /// 媒体类型
    let mediaType: WatchMediaType
    
    /// 最后修改时间
    let modifiedAt: Date
    
    /// 下载来源（Mac Server 的 URL，如果是下载过来的）
    let sourceURL: String?
    
    init(id: String, fileName: String, filePath: String, fileSize: Int64,
         mediaType: WatchMediaType, modifiedAt: Date = Date(), sourceURL: String? = nil) {
        self.id = id
        self.fileName = fileName
        self.filePath = filePath
        self.fileSize = fileSize
        self.mediaType = mediaType
        self.modifiedAt = modifiedAt
        self.sourceURL = sourceURL
    }
    
    /// 通过 FileManager attributes 创建
    static func fromFile(fileURL: URL, sourceURL: String? = nil) -> WatchMediaFile? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path) else {
            return nil
        }
        
        let fileName = fileURL.lastPathComponent
        let ext = fileURL.pathExtension.lowercased()
        
        let mediaType: WatchMediaType
        switch ext {
        case "mp4", "m4v", "mov", "3gp", "m4b":
            mediaType = .video
        case "mp3", "m4a", "aac", "wav":
            mediaType = .audio
        case "flac", "ogg", "oga", "opus", "wma", "ape":
            mediaType = .audio  // 可能需要转码，但先标记为 audio
        default:
            mediaType = .unknown
        }
        
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modifiedAt = attributes[.modificationDate] as? Date ?? Date()
        
        // ID：用 SHA256(路径 + 大小 + 修改时间) 的前 16 个 hex 字符
        // 注意：之前方案是直接对路径逐字节 hex encode 再 prefix(16)，对 /Users/users… 这类
        // 有统一目录前缀的场景会导致前 8 字节完全相同，碰撞率极高（SwiftUI ForEach 会
        // 报 "ID occurs multiple times" 并引发未定义行为，严重时断言崩溃）。
        // CryptoKit/SHA256 watchOS 6.0+ 可用（部署目标 10.0 满足），直接使用。
        var hasher = SHA256()
        if let pathData = fileURL.path.data(using: .utf8) { hasher.update(data: pathData) }
        withUnsafeBytes(of: fileSize.bigEndian) { hasher.update(bufferPointer: $0) }
        withUnsafeBytes(of: modifiedAt.timeIntervalSince1970.bitPattern) { hasher.update(bufferPointer: $0) }
        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02hhx", $0) }.joined()
        let id = String(hex.prefix(16))

        return WatchMediaFile(
            id: id,
            fileName: fileName,
            filePath: fileURL.path,
            fileSize: fileSize,
            mediaType: mediaType,
            modifiedAt: modifiedAt,
            sourceURL: sourceURL
        )
    }
    
    /// 格式化的文件大小
    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
    
    /// SF Symbol 图标名
    var symbolName: String {
        switch mediaType {
        case .video: return "film"
        case .audio: return "music.note"
        case .directory: return "folder"
        case .unknown: return "doc"
        }
    }
}
