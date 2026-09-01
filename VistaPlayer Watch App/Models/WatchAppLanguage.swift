//
//  WatchAppLanguage.swift
//  VistaPlayer Watch App
//
//  界面语言选项（跟随系统 + 50 种语言）
//

import Foundation
import SwiftUI

/// App 界面语言。rawValue = locale code（供 UserDefaults 持久化与 .lproj 查找）。
enum WatchAppLanguage: String, CaseIterable, Identifiable {
    case system
    case englishUS = "en-US"
    case arabic = "ar"
    case bangla = "bn"
    case catalan = "ca"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"
    case croatian = "hr"
    case czech = "cs"
    case danish = "da"
    case dutch = "nl"
    case englishAustralia = "en-AU"
    case englishCanada = "en-CA"
    case englishUK = "en-GB"
    case finnish = "fi"
    case french = "fr"
    case frenchCanada = "fr-CA"
    case german = "de"
    case greek = "el"
    case gujarati = "gu"
    case hebrew = "he"
    case hindi = "hi"
    case hungarian = "hu"
    case indonesian = "id"
    case italian = "it"
    case japanese = "ja"
    case kannada = "kn"
    case korean = "ko"
    case malay = "ms"
    case malayalam = "ml"
    case marathi = "mr"
    case norwegian = "nb"
    case odia = "or"
    case polish = "pl"
    case portugueseBrazil = "pt-BR"
    case portuguesePortugal = "pt-PT"
    case punjabi = "pa"
    case romanian = "ro"
    case russian = "ru"
    case slovak = "sk"
    case slovenian = "sl"
    case spanishMexico = "es-MX"
    case spanishSpain = "es"
    case swedish = "sv"
    case tamil = "ta"
    case telugu = "te"
    case thai = "th"
    case turkish = "tr"
    case ukrainian = "uk"
    case urdu = "ur"
    case vietnamese = "vi"

    var id: String { rawValue }

    /// locale code；`.system` 为 nil（交由系统解析）
    var languageCode: String? {
        self == .system ? nil : rawValue
    }

    var locale: Locale? {
        languageCode.map { Locale(identifier: $0) }
    }

    /// RTL 语言（阿拉伯语 / 希伯来语 / 乌尔都语）需联动布局方向
    var isRTL: Bool {
        switch self {
        case .arabic, .hebrew, .urdu: return true
        default: return false
        }
    }

    var layoutDirection: LayoutDirection {
        isRTL ? .rightToLeft : .leftToRight
    }

    /// 各语言的自称（语言列表里展示，保证用户看不懂当前语言时也能找回母语）
    var nativeName: String {
        switch self {
        case .system: return "" // 展示层用 L("跟随系统")
        case .englishUS: return "English (U.S.)"
        case .arabic: return "العربية"
        case .bangla: return "বাংলা"
        case .catalan: return "Català"
        case .chineseSimplified: return "简体中文"
        case .chineseTraditional: return "繁體中文"
        case .croatian: return "Hrvatski"
        case .czech: return "Čeština"
        case .danish: return "Dansk"
        case .dutch: return "Nederlands"
        case .englishAustralia: return "English (Australia)"
        case .englishCanada: return "English (Canada)"
        case .englishUK: return "English (U.K.)"
        case .finnish: return "Suomi"
        case .french: return "Français"
        case .frenchCanada: return "Français (Canada)"
        case .german: return "Deutsch"
        case .greek: return "Ελληνικά"
        case .gujarati: return "ગુજરાતી"
        case .hebrew: return "עברית"
        case .hindi: return "हिन्दी"
        case .hungarian: return "Magyar"
        case .indonesian: return "Bahasa Indonesia"
        case .italian: return "Italiano"
        case .japanese: return "日本語"
        case .kannada: return "ಕನ್ನಡ"
        case .korean: return "한국어"
        case .malay: return "Bahasa Melayu"
        case .malayalam: return "മലയാളം"
        case .marathi: return "मराठी"
        case .norwegian: return "Norsk bokmål"
        case .odia: return "ଓଡ଼ିଆ"
        case .polish: return "Polski"
        case .portugueseBrazil: return "Português (Brasil)"
        case .portuguesePortugal: return "Português (Portugal)"
        case .punjabi: return "ਪੰਜਾਬੀ"
        case .romanian: return "Română"
        case .russian: return "Русский"
        case .slovak: return "Slovenčina"
        case .slovenian: return "Slovenščina"
        case .spanishMexico: return "Español (México)"
        case .spanishSpain: return "Español (España)"
        case .swedish: return "Svenska"
        case .tamil: return "தமிழ்"
        case .telugu: return "తెలుగు"
        case .thai: return "ไทย"
        case .turkish: return "Türkçe"
        case .ukrainian: return "Українська"
        case .urdu: return "اردو"
        case .vietnamese: return "Tiếng Việt"
        }
    }

    /// 设置页「语言」行右侧显示的当前语言名
    var displayName: String {
        self == .system ? L("跟随系统") : nativeName
    }
}
