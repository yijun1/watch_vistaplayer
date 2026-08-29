//
//  WatchArtworkLoader.swift
//  VistaPlayer Watch App
//
//  专辑封面提取（播放器舞台 + NowPlaying 锁屏封面共用）：
//    - AVPlayer 路由（mp3/m4a/aac/wav 等）：AVAsset commonMetadata 的 artwork（ID3/iTunes 标签）
//    - FLAC fallback 路由：手动解析 FLAC METADATA_BLOCK_PICTURE（block type = 6）
//    - 其他（ogg/wma/ape 等）：暂无内嵌封面解析，返回 nil，UI 回落到类型图标
//

import Foundation
import AVFoundation
import UIKit

enum WatchArtworkLoader {

    /// 统一入口：按扩展名选解析路径。无封面/解析失败 → nil。
    static func load(url: URL) async -> UIImage? {
        let ext = url.pathExtension.lowercased()
        let raw: UIImage?
        if ext == "flac" {
            // watchOS AVAsset 不支持 FLAC，走手动解析
            raw = loadFLACPicture(url: url)
        } else {
            raw = await loadAVAssetArtwork(url: url)
        }
        guard let raw else { return nil }
        return normalized(raw)
    }

    /// 归一化为标准 RGB 位图并重限尺寸。
    /// 内嵌封面可能是 HEIC / CMYK JPEG 等格式，直接交给 MPMediaItemArtwork 时
    /// watchOS ImageIO 无法重编码（报 findWriterForTypeAndAlternateType 'public.heic'），
    /// 导致 Now Playing 注册异常，进而使后台音频被系统挂起（返回主页后无声）。
    static func normalized(_ image: UIImage, maxPixels: CGFloat = 240) -> UIImage {
        // UIGraphicsImageRenderer 在 watchOS 不可用，用 CGBitmapContext 重绘
        guard let cg = image.cgImage else { return image }
        let srcW = CGFloat(cg.width), srcH = CGFloat(cg.height)
        guard srcW > 0, srcH > 0 else { return image }
        let scale = min(1, maxPixels / max(srcW, srcH))
        let w = max(1, Int(srcW * scale))
        let h = max(1, Int(srcH * scale))
        guard let ctx = CGContext(
            data: nil, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return image }
        return UIImage(cgImage: out)
    }

    // MARK: - AVAsset 内嵌封面（ID3v2 APIC / iTunes covr 等）

    private static func loadAVAssetArtwork(url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        do {
            // watchOS SDK 没有 asset-based 的 filteredBy 重载，
            // 先异步加载 commonMetadata，再按 artwork key 过滤
            let metadata = try await asset.load(.commonMetadata)
            let items = AVMetadataItem.metadataItems(
                from: metadata,
                withKey: AVMetadataKey.commonKeyArtwork,
                keySpace: .common
            )
            for item in items {
                // dataValue 属性已于 watchOS 9 弃用，改用异步 load(.dataValue)
                if let data = try? await item.load(.dataValue),
                   let image = UIImage(data: data) {
                    return image
                }
            }
        } catch {
            print("🖼 [Artwork] AVAsset 读取封面失败: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - FLAC METADATA_BLOCK_PICTURE 手动解析

    /// FLAC 容器结构："fLaC" magic + 若干 metadata block
    /// （每块：1 字节 [last-block 标志 | 类型 7bit] + 3 字节大端长度 + payload）。
    /// type=6 即 PICTURE block。
    private static func loadFLACPicture(url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count > 4,
              data.prefix(4) == Data([0x66, 0x4C, 0x61, 0x43]) // "fLaC"
        else { return nil }

        var offset = 4
        while offset + 4 <= data.count {
            let header = data[offset]
            let isLast = (header & 0x80) != 0
            let blockType = header & 0x7F
            let length = Int(data[offset + 1]) << 16 | Int(data[offset + 2]) << 8 | Int(data[offset + 3])
            offset += 4
            guard offset + length <= data.count else { return nil }
            if blockType == 6 {
                return parsePictureBlock(data: data, offset: offset, length: length)
            }
            offset += length
            if isLast { break }
        }
        return nil
    }

    /// PICTURE block payload：type(4) + mimeLen(4)+mime + descLen(4)+desc
    /// + width/height/depth/colors(16) + dataLen(4) + data
    private static func parsePictureBlock(data: Data, offset: Int, length: Int) -> UIImage? {
        var p = offset
        let end = offset + length

        func readBE32() -> Int? {
            guard p + 4 <= end else { return nil }
            let v = Int(data[p]) << 24 | Int(data[p + 1]) << 16 | Int(data[p + 2]) << 8 | Int(data[p + 3])
            p += 4
            return v
        }
        func skip(_ n: Int) -> Bool {
            guard n >= 0, p + n <= end else { return false }
            p += n
            return true
        }

        guard readBE32() != nil,                           // picture type
              let mimeLen = readBE32(), skip(mimeLen),     // MIME 字符串
              let descLen = readBE32(), skip(descLen),     // 描述字符串
              skip(16),                                    // width/height/depth/colors
              let dataLen = readBE32(),
              dataLen > 0, p + dataLen <= end
        else { return nil }

        return UIImage(data: data.subdata(in: p..<(p + dataLen)))
    }
}
