import DesignSystem
import PlayerKit
import SwiftUI

/// 设置页（§8）：播放 / 字幕 / 解码 / 缓存 / 高级(mpv 透传) / 关于。
/// 绑定 AppSettings（§7 UserDefaults 持久化 + mpv 声明式映射）。
struct SettingsView: View {

    @ObservedObject var settings: AppSettings

    var body: some View {
        NavigationStack {
            Form {
                generalSection
                playbackSection
                trackSection
                subtitleAppearanceSection
                gestureSection
                decodingSection
                cacheSection
                advancedSection
                aboutSection
            }
            .navigationTitle(Text(L("设置")))
            .tint(DSColor.accent)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - 通用

    private var generalSection: some View {
        Section {
            Picker(L("语言"), selection: $settings.appLanguage) {
                Text(L("跟随系统")).tag(AppLanguage.system)
                Text(L("简体中文")).tag(AppLanguage.simplifiedChinese)
                Text(L("English")).tag(AppLanguage.english)
            }
        } header: {
            Text(L("通用"))
        } footer: {
            Text(L("切换立即生效；系统界面（如文件选择器）跟随系统语言。"))
        }
    }

    // MARK: - 播放

    private var playbackSection: some View {
        Section(L("播放")) {
            Picker(L("循环模式"), selection: $settings.loopMode) {
                Text(L("关")).tag(LoopMode.off)
                Text(L("单集循环")).tag(LoopMode.single)
                Text(L("列表循环")).tag(LoopMode.list)
                Text(L("随机播放")).tag(LoopMode.shuffle)
            }
            Toggle(L("断点续播"), isOn: $settings.resumePlayback)
            Toggle(L("精确跳转"), isOn: $settings.preciseSeek)
            Toggle(L("横屏视频自动旋转"), isOn: $settings.autoRotateLandscape)
        }
    }

    // MARK: - 字幕与音轨

    private var trackSection: some View {
        Section {
            NavigationLink {
                LanguagePickerView(titleKey: "首选字幕语言",
                                   languages: $settings.preferredSubtitleLanguages)
            } label: {
                HStack {
                    Text(L("首选字幕语言"))
                    Spacer()
                    Text(settings.preferredSubtitleLanguages.joined(separator: ", "))
                        .foregroundStyle(DSColor.textSecondary)
                        .lineLimit(1)
                }
            }
            NavigationLink {
                LanguagePickerView(titleKey: "首选音轨语言",
                                   languages: $settings.preferredAudioLanguages)
            } label: {
                HStack {
                    Text(L("首选音轨语言"))
                    Spacer()
                    Text(settings.preferredAudioLanguages.joined(separator: ", "))
                        .foregroundStyle(DSColor.textSecondary)
                        .lineLimit(1)
                }
            }
        } header: {
            Text(L("字幕与音轨"))
        } footer: {
            Text(L("按优先级排列，靠前的语言优先。选轨规则：精确匹配 → 前缀模糊 → 容器默认 → 首轨。"))
        }
    }

    // MARK: - 字幕外观

    private var subtitleAppearanceSection: some View {
        Section {
            Picker(L("字幕大小"), selection: $settings.subtitleScale) {
                Text(L("小")).tag(0.5)
                Text(L("标准")).tag(1.0)
                Text(L("大")).tag(1.5)
                Text(L("特大")).tag(2.0)
            }
        } header: {
            Text(L("字幕外观"))
        } footer: {
            Text(L("重启播放会话后生效。"))
        }
    }

    // MARK: - 手势

    private var gestureSection: some View {
        Section(L("手势")) {
            Stepper(String(format: L("满幅滑动跳转 %llds"), settings.gestureSeekSeconds),
                    value: $settings.gestureSeekSeconds, in: 30...180, step: 30)
            Picker(L("长按临时倍速"), selection: $settings.longPressSpeed) {
                Text(L("1.5×")).tag(1.5)
                Text(L("2×")).tag(2.0)
                Text(L("3×")).tag(3.0)
            }
            Toggle(L("交换左右半屏（亮度/音量）"), isOn: $settings.invertGestureSides)
        }
    }

    // MARK: - 解码

    private var decodingSection: some View {
        Section {
            Toggle(L("硬件解码（VideoToolbox）"), isOn: $settings.hardwareDecoding)
        } header: {
            Text(L("解码"))
        } footer: {
            Text(L("关闭后使用软件解码。重启播放会话后生效。"))
        }
    }

    // MARK: - 网络缓存

    private var cacheSection: some View {
        Section(L("网络缓存")) {
            Toggle(L("启用缓存"), isOn: $settings.cacheEnabled)
            Stepper(String(format: L("缓存时长 %llds"), settings.cacheSeconds),
                    value: $settings.cacheSeconds, in: 5...300, step: 5)
            Stepper(String(format: L("缓存上限 %lldMB"), settings.cacheMaxMegabytes),
                    value: $settings.cacheMaxMegabytes, in: 32...1024, step: 32)
        }
    }

    // MARK: - 高级

    private var advancedSection: some View {
        Section {
            TextEditor(text: $settings.advancedOptions)
                .font(.footnote.monospaced())
                .frame(minHeight: 100)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        } header: {
            Text(L("高级（mpv option 透传）"))
        } footer: {
            Text(L("每行一条 key=value，# 开头为注释；可覆盖上方所有映射项。非法 option 启动时静默跳过。"))
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section(L("关于")) {
            NavigationLink(L("开源许可证")) {
                LicensesView()
            }
        }
    }
}

/// 开源许可证声明（§9 合规：LGPL 组件列示 + 许可证全文 + 源码获取方式）。
struct LicensesView: View {

    private struct Entry: Identifiable {
        /// bundle 内 Resources/Licenses/<id>.txt 的许可证全文
        let id: String
        let license: String
    }

    private let entries: [Entry] = [
        Entry(id: "mpv", license: "LGPL-2.1"),
        Entry(id: "FFmpeg", license: "LGPL-2.1"),
        Entry(id: "libass", license: "ISC"),
        Entry(id: "libplacebo", license: "LGPL-2.1"),
        Entry(id: "FreeType", license: "FTL"),
        Entry(id: "FriBidi", license: "LGPL-2.1"),
        Entry(id: "HarfBuzz", license: "MIT (Old Style)"),
        Entry(id: "libsmb2", license: "LGPL-2.1"),
        Entry(id: "AMSMB2", license: "MIT / LGPL-2.1"),
        Entry(id: "fast_float", license: "Apache-2.0 / BSL-1.0 / MIT"),
        Entry(id: "Vulkan-Headers", license: "Apache-2.0"),
    ]

    /// id → bundle 资源文件名（小写）
    private func resourceName(for id: String) -> String {
        switch id {
        case "FFmpeg": return "ffmpeg"
        case "FreeType": return "freetype"
        case "FriBidi": return "fribidi"
        case "HarfBuzz": return "harfbuzz"
        case "AMSMB2": return "amsmb2"
        case "Vulkan-Headers": return "vulkan-headers"
        default: return id
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(entries) { entry in
                    NavigationLink {
                        LicenseTextView(title: entry.id,
                                        resourceName: resourceName(for: entry.id))
                    } label: {
                        HStack {
                            Text(entry.id)
                            Spacer()
                            Text(entry.license)
                                .foregroundStyle(DSColor.textSecondary)
                        }
                    }
                }
            }
            Section {
                Text(L("mpv 与 FFmpeg 以 LGPL v2.1 构建（mpv -Dgpl=false，FFmpeg 未启用 --enable-gpl），libmpv 以动态框架嵌入；SMB 支持由 AMSMB2 与 libsmb2（LGPL-2.1）以动态库提供，均可在不重新编译本应用的情况下替换。AMSMB2 自身代码为 MIT，其上游仓库整体按 LGPL-2.1 声明（因默认静态链接 libsmb2），本应用已改为动态链接。对应源码（mpv v0.39.0、FFmpeg n7.1、libass 0.17.3、libplacebo v7.349.0、FreeType 2.13.3、FriBidi v1.0.16、HarfBuzz 10.1.0、libsmb2、fast_float v7.0.0、Vulkan-Headers v1.4.309）见各上游公开仓库 github.com/mpv-player/mpv、github.com/FFmpeg/FFmpeg、github.com/libass/libass、github.com/haasn/libplacebo、github.com/freetype、github.com/fribidi/fribidi、github.com/harfbuzz/harfbuzz、github.com/sahlberg/libsmb2、github.com/amosavian/AMSMB2、github.com/fastfloat/fast_float、github.com/KhronosGroup/Vulkan-Headers；完整交叉编译脚本随源码仓库提供（Vendor/scripts/build-mpv-ios.sh）。"))
                    .font(.footnote)
                    .foregroundStyle(DSColor.textSecondary)
            }
        }
        .navigationTitle(Text(L("开源许可证")))
    }
}

/// 单个组件的许可证全文（Resources/Licenses/<name>.txt）。
private struct LicenseTextView: View {

    let title: String
    let resourceName: String

    private var text: String {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "txt"),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            return L("许可证文本缺失")
        }
        return content
    }

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(DSColor.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .textSelection(.enabled)
        }
        .navigationTitle(Text(title))
    }
}

/// 语言优先级选择器（§7）：上半部为当前优先级列表（左滑删除），
/// 下半部常用语言点击追加到末尾。存储仍是语言码数组，与轨道级联逻辑不变。
struct LanguagePickerView: View {

    let titleKey: String
    @Binding var languages: [String]

    /// 常用语言（code 直接进选轨匹配，展示名走系统本地化）。
    private static let commonCodes = [
        "zh-Hans", "zh-Hant", "zh", "chs", "cht", "en", "ja", "ko",
        "fr", "de", "es", "ru", "it", "pt",
    ]

    private var candidates: [String] {
        Self.commonCodes.filter { !languages.contains($0) }
    }

    var body: some View {
        List {
            Section {
                if languages.isEmpty {
                    Text(L("未设置语言偏好"))
                        .foregroundStyle(DSColor.textSecondary)
                }
                ForEach(languages, id: \.self) { code in
                    Label {
                        Text(displayName(for: code))
                    } icon: {
                        Text(String(format: L("%lld"), (languages.firstIndex(of: code) ?? 0) + 1))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DSColor.accent)
                    }
                }
                .onDelete { indexSet in
                    languages.remove(atOffsets: indexSet)
                }
            } header: {
                Text(L("优先级（从高到低）"))
            } footer: {
                Text(L("左滑删除；从下方追加会排到末尾。"))
            }

            Section(L("添加语言")) {
                ForEach(candidates, id: \.self) { code in
                    Button {
                        languages.append(code)
                    } label: {
                        HStack {
                            Text(displayName(for: code))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            Text(code)
                                .font(.caption)
                                .foregroundStyle(DSColor.textSecondary)
                        }
                    }
                }
            }
        }
        .navigationTitle(Text(L(titleKey)))
    }

    /// 系统本地化语言名；取不到时直接展示语言码。
    private func displayName(for code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

#Preview {
    SettingsView(settings: AppSettings())
}
