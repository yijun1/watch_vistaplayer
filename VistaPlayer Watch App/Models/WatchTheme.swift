//
//  WatchTheme.swift
//  VistaPlayer Watch App
//
//  主题配色 —— 1:1 复刻 iOS 端 Packages/DesignSystem/DSColor 的深色影院风：
//  纯黑底 + 白 8% 面板 + 白 20% 描边 + VLC 品牌橙 #FF8A00。
//  watchOS target 内无 DesignSystem 包，故在此重建一份同名语义的常量。
//

import SwiftUI

enum WatchTheme {
    /// 纯黑底
    static let background = Color.black
    /// 分组区块底（白 11% 灰阶，对齐 DSColor.secondaryBackground）
    static let secondaryBackground = Color(white: 0.11)
    /// 卡片 / 列表行底
    static let panel = Color.white.opacity(0.08)
    /// 面板 0.5px 描边
    static let panelStroke = Color.white.opacity(0.2)
    /// 品牌橙 #FF8A00（对齐 DSColor.accent / VLC 锥桶橙）
    static let accent = Color(red: 1.0, green: 0.541, blue: 0.0)
    /// 主文字
    static let textPrimary = Color.white
    /// 次文字（白 65%）
    static let textSecondary = Color.white.opacity(0.65)
    /// 弱化文字（白 40%，三级信息）
    static let textTertiary = Color.white.opacity(0.4)
    /// 极浅内容底（白 5%，汽水音乐风的弱卡片）
    static let cardSoft = Color.white.opacity(0.05)
    /// 细分隔线（白 8%）
    static let hairline = Color.white.opacity(0.08)
}
