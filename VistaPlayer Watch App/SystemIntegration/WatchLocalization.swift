//
//  WatchLocalization.swift
//  VistaPlayer Watch App
//
//  运行期界面语言切换（移植自 iOS 端 RuntimeLocalization）
//

import Foundation
import ObjectiveC

/// 运行期界面语言切换：
/// `.environment(\.locale)` 只影响格式化，不改变 Text 的字符串查表语言，
/// 因此这里将 `Bundle.main` 的类替换为 `WatchLanguageBundle`，把查表重定向到
/// 目标语言的 `.lproj`（catalog 编译为每语言一个 legacy Localizable.strings；
/// 源语言 zh-Hans 无独立 .lproj，用 NSNull 标记走 key 直通——key 即中文）。
/// 配合 `AppleLanguages`（下次启动系统层生效）实现免重启即时切换。
enum WatchLocalization {

    private static var bundleKey: UInt8 = 0

    private final class WatchLanguageBundle: Bundle, @unchecked Sendable {
        override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
            let target = objc_getAssociatedObject(self, &WatchLocalization.bundleKey)
            // NSNull 标记 = 源语言（zh-Hans）：词条 key 即中文，直接返回。
            // （源语言不生成独立 .lproj，Xcode 只编译翻译语言。）
            if target is NSNull {
                return value ?? key
            }
            if let bundle = target as? Bundle,
               let translated = bundle.optionalLocalizedString(forKey: key, value: value, table: tableName) {
                return translated
            }
            return super.localizedString(forKey: key, value: value, table: tableName)
        }
    }

    /// 词 catalog 的 sourceLanguage（key 即该语言文本，无独立 .lproj）。
    private static let sourceLanguageCode = "zh-Hans"

    /// 进程内只执行一次：替换 Bundle.main 的 isa。
    static func install() {
        object_setClass(Bundle.main, WatchLanguageBundle.self)
    }

    /// 切换查表目标；`.system` 清除重定向（回落主 Bundle 默认解析）。
    static func apply(_ language: WatchAppLanguage) {
        install()
        let target: Any?
        if language == .system {
            target = nil // 跟随系统：清除重定向，回落主 Bundle 默认解析
        } else if language.languageCode == sourceLanguageCode {
            target = NSNull() // 源语言直通
        } else {
            target = language.languageCode.flatMap { code in
                Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
            }
        }
        objc_setAssociatedObject(Bundle.main, &bundleKey, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

/// 界面字符串运行期查表：SwiftUI `Text("key")` / `String(localized:)`
/// 走 swift-foundation 通道，语言表在进程启动时锁定，无法运行期切换；
/// 这里统一改走 ObjC `Bundle.localizedString`（已被 WatchLocalization 重定向），
/// 语言切换即时生效。注意：经 L() 的 key 不会被编译器提取进 catalog，
/// 新增文案需手动维护 Localizable.xcstrings。
/// 非插值场景直接 `Text(L("…"))`；含格式符用 `String(format: L("…"), args)`。
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

private extension Bundle {
    /// 目标语言缺少词条时返回 nil（回落主 Bundle），而不是返回 key 本身。
    func optionalLocalizedString(forKey key: String, value: String?, table: String?) -> String? {
        let translated = localizedString(forKey: key, value: value, table: table)
        return translated == key ? nil : translated
    }
}
