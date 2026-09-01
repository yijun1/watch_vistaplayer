//
//  WatchLyricsLoader.swift
//  VistaPlayer Watch App
//
//  LRC 歌词加载（纯函数，无外部依赖）：
//    - 查找顺序：音频文件同目录 <同名>.lrc → Documents/Downloads/Other/<同名>.lrc
//      （下载管线会把 .lrc 归档到 Other，与音频文件分开，这里兜底）
//    - 编码：UTF-8 失败回落 GB18030（中文歌词常见 GBK）
//    - 解析：一行可有多个时间标签（[mm:ss.xx]，同一文本展开为多行）；
//      [ti:]/[ar:] 等元数据行忽略；[offset:±ms] 全局平移；空文本行丢弃；按时间排序
//    - 无歌词文件 / 解析为空 → 返回 []，调用方据此保持 UI 现状
//

import Foundation
import CoreFoundation

/// 一行同步歌词（time 单位秒）
struct WatchLyricLine: Equatable {
    let time: TimeInterval
    let text: String
}

enum WatchLyricsLoader {

    /// 加载音频文件对应的同名 .lrc；找不到或解析为空返回 []
    static func load(for file: WatchMediaFile) -> [WatchLyricLine] {
        let audioURL = URL(fileURLWithPath: file.filePath)
        let base = audioURL.deletingPathExtension()

        var candidates = [
            base.appendingPathExtension("lrc"),
            base.appendingPathExtension("LRC"),
        ]
        // 下载管线把 .lrc 归档到 Downloads/Other，与 Audio 目录的音频分开
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let otherDir = docs.appendingPathComponent("Downloads/Other", isDirectory: true)
        let otherBase = otherDir.appendingPathComponent(base.lastPathComponent)
        candidates.append(otherBase.appendingPathExtension("lrc"))
        candidates.append(otherBase.appendingPathExtension("LRC"))

        let fm = FileManager.default
        guard let url = candidates.first(where: { fm.fileExists(atPath: $0.path) }),
              let data = try? Data(contentsOf: url),
              let text = decode(data) else {
            return []
        }
        return parse(text)
    }

    // MARK: - 解码（UTF-8，回落 GB18030）

    private static func decode(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb18030)
    }

    // MARK: - 解析

    /// 解析 LRC 文本为按时间排序的行（纯函数，便于测试）
    static func parse(_ text: String) -> [WatchLyricLine] {
        // [mm:ss] / [mm:ss.x] / [mm:ss.xx] / [mm:ss.xxx]
        guard let tagRe = try? NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#),
              let offsetRe = try? NSRegularExpression(pattern: #"\[offset:\s*([+-]?\d+)\]"#)
        else { return [] }

        var offset: TimeInterval = 0
        var lines: [WatchLyricLine] = []

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let ns = line as NSString
            let full = NSRange(location: 0, length: ns.length)

            // 全局偏移标签
            if let m = offsetRe.firstMatch(in: line, range: full),
               let ms = Double(ns.substring(with: m.range(at: 1))) {
                offset = ms / 1000.0
                continue
            }

            let tags = tagRe.matches(in: line, range: full)
            guard !tags.isEmpty else { continue }  // [ti:]/[ar:] 等元数据行

            // 文本 = 去掉所有时间标签后的剩余部分
            var lyric = line
            for m in tags.reversed() {
                lyric = (lyric as NSString).replacingCharacters(in: m.range, with: "")
            }
            lyric = lyric.trimmingCharacters(in: .whitespaces)

            guard !lyric.isEmpty else { continue }

            for m in tags {
                guard let min = Double(ns.substring(with: m.range(at: 1))),
                      let sec = Double(ns.substring(with: m.range(at: 2))) else { continue }
                lines.append(WatchLyricLine(time: min * 60 + sec, text: lyric))
            }
        }

        if offset != 0 {
            lines = lines.map { WatchLyricLine(time: max(0, $0.time + offset), text: $0.text) }
        }
        return lines.sorted { $0.time < $1.time }
    }
}
