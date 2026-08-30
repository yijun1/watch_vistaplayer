# VistaPlayer for iOS — 技术实现方案

> 目标：一款现代 iPhone 视频播放器，全格式、局域网服务器支持、可上架 App Store（闭源）。
> 参考：IINA（架构设计）、mpv（播放内核）、tmp/player（macOS 版 VistaPlayer 的 MVVM/功能设计）。
> 已确认决策：**libmpv 内核** · **本地 + SMB/WebDAV 媒体源** · **闭源上架 App Store**。

---

## 1. 产品定位与范围

| 项 | 内容 |
|---|---|
| 平台 | iOS 17+（iPhone 优先，iPad 适配），SwiftUI + 少量 UIKit 桥接 |
| 播放内核 | libmpv（LGPL v2.1 构建）+ FFmpeg + libass + VideoToolbox 硬解 |
| 媒体源 | 本地文件（文件 App/相册导入/隔空投送）、http(s)/HLS 流、SMB、WebDAV |
| 核心卖点 | 全格式 + ASS 特效字幕 + 双字幕 + 手势体系 + 缩略图预览 + 断点续播 + 画中画/后台音频 |
| 不做 | yt-dlp 在线视频抓取（ToS 风险）、BT/磁力下载（审核风险）、DRM 内容 |

---

## 2. 整体架构（借鉴 IINA 三层模型）

```
┌─ UI 层 (SwiftUI) ─────────────────────────────────────────────┐
│  HomeView / PlayerView / PlaylistSheet / SettingsView          │
│  只与 PlayerCore 交互，从不直接碰 mpv                            │
├─ 播放核心层 ───────────────────────────────────────────────────┤
│  PlayerCore（状态机/播放列表/轨道管理/字幕匹配/历史）             │
│  EventBus（NotificationCenter → Combine 事件分发）               │
│  PlaybackInfo（@Published 集中状态，UI 直通绑定）                │
├─ 桥接层 ──────────────────────────────────────────────────────┤
│  MPVController（libmpv C API 唯一封装点）                        │
│  MPVOption / MPVCommand / MPVProperty 常量表（脚本生成）          │
├─ 渲染层 ──────────────────────────────────────────────────────┤
│  VideoRenderView (UIViewRepresentable)                         │
│  CAEAGLLayer + EAGLContext + mpv_render_context (GLES)         │
├─ 基础设施 ─────────────────────────────────────────────────────┤
│  MediaSourceService(SMB/WebDAV/Local)                       │
│  SwiftData(历史/播放列表/字幕设置) · UserDefaults(偏好→mpv 映射)  │
└────────────────────────────────────────────────────────────────┘
```

模块划分（Swift Package 化，便于单测与编译提速）：

- `MPVCore` — MPVController + 常量表 + 渲染视图（依赖 libmpv.xcframework）
- `PlayerKit` — PlayerCore、状态机、轨道模型、字幕匹配器、事件总线
- `MediaSources` — Local / SMB / WebDAV 三个 provider，统一 `MediaSource` 协议
- `DesignSystem` — 深色影院风组件库（玻璃拟态面板、OSD toast、控制条）
- `VistaPlayer` (App) — SwiftUI 页面、导航、系统集成（PiP/NowPlaying/后台）

目录结构：

```
VistaPlayer/
├── VistaPlayer/               # App 层
│   ├── App/VistaPlayerApp.swift
│   ├── Views/{Home,Player,Settings,...}
│   ├── SystemIntegration/{PiPController,NowPlayingController,AudioSessionManager}
│   └── Resources/Assets.xcassets, Localizable.xcstrings, PrivacyInfo.xcprivacy
├── Packages/
│   ├── MPVCore/               # MPVController.swift, MPVOption.swift(生成), VideoRenderView.swift
│   ├── PlayerKit/             # PlayerCore.swift, PlayerState.swift, PlaybackInfo.swift,
│   │                          # Track.swift, SubtitleMatcher.swift, EventBus.swift
│   ├── MediaSources/          # MediaSource.swift(协议), LocalSource, SMBSource, WebDAVSource          
│   └── DesignSystem/
├── Vendor/
│   └── scripts/build-mpv-ios.sh   # 交叉编译脚本（产出 xcframework，不进 git 产物）
└── docs/TECHNICAL_DESIGN.md   # 本文档落盘副本
```

---

## 3. 播放内核集成（工作量最大的一块）

### 3.1 交叉编译管线（`Vendor/scripts/build-mpv-ios.sh`）

官方无 iOS 构建脚本，需自建 meson cross file（`arm64-apple-ios`、`arm64-apple-ios-simulator`），依赖链自底向上编译，全部 **关 GPL**：

| 依赖 | 用途 | 构建要点 |
|---|---|---|
| FFmpeg (≥6.0) | 解封装/解码 | **不加 `--enable-gpl`**，不含 x264；启用 videotoolbox、network 协议（http/hls/rtsp） |
| libass (≥0.17) | 字幕/OSD | 依赖 freetype、fribidi、harfbuzz；iOS 用 **CoreText font provider** 替代 fontconfig |
| libplacebo | 色彩/HDR | mpv 硬依赖，iOS 仅需基础构建 |
| uchardet / lua | 编码检测/脚本（可选） | lua 可裁剪以缩小体积 |
| mpv | libmpv | `-Dgpl=false -Dcplayer=false -Dlibmpv=true -Dios-gl=enabled -Dvideotoolbox-gl=disabled -Dgl=enabled -Dplain-gl=enabled`（iOS 硬解 interop 走 ios-gl/hwdec_ios_gl；videotoolbox-gl 是 macOS CGL 路径，与 ios-gl 在 `hwdec_vt.h` 互斥。plain-gl 用于置位 `features['gl']`——libmpv 的 OpenGL render API 编在其下，而 ios-gl 不置位） |

产物：`libmpv.xcframework`（device + simulator slice）。**以动态框架嵌入**，满足 LGPL「可替换」要求。

> 风险缓冲：先跑通最小链路（mpv + FFmpeg + libass，软解 + GLES 渲染播 mp4），再逐个开启 VideoToolbox、libplacebo HDR。可参考社区项目 `mpv-ios`/`FFmpeg-iOS-build-script` 的 cross file。

### 3.2 MPVController 桥接层（对照 IINA `iina/MPVController.swift` 模式重写，不复制代码）

- **初始化顺序**：`mpv_create` → 批量 `setOption`（Preference 映射）→ `mpv_set_wakeup_callback` → 注册 `mpv_observe_property` 属性表 → `mpv_initialize` → `vo=libmpv`、`hwdec=videotoolbox-copy`（失败后降级软解；零拷贝 `videotoolbox` 的 ios-gl 互操作在 iOS 上 NV12 色度面颜色错误——mpv#7846，默认不用，可由高级透传 `hwdec=videotoolbox` 手动开启）
- **事件循环**：wakeup 回调 → 专用 `DispatchQueue(.userInitiated)` 内 `mpv_wait_event(0)` 非阻塞排空 → 分发主线程 EventBus
- **属性封装**：`setFlag/setInt/setDouble/setString/getXXX` + `command(.loadfile, args:)`
- **常量表生成**：写脚本解析 `mpv-master/DOCS/interface-changes.rst` 与 options 文档，生成 `MPVOption.swift / MPVCommand.swift / MPVProperty.swift`（思路取自 IINA `other/parse_doc.rb`，自行实现）
- **偏好同步**：UserDefaults KVO → `setOption` 自动同步（声明式映射表）

### 3.3 渲染管线

- `VideoRenderView: UIViewRepresentable` 包 `CAEAGLLayer`（`kEAGLDrawablePropertyRetainedBacking=NO`，支持 HDR 时 `RGB10A8`）
- `mpv_render_context_create(api=MPV_RENDER_API_TYPE_OPENGL)` + `mpv_render_context_set_update_callback` 驱动重绘
- `CADisplayLink` 按屏幕刷新率调用 `mpv_render_context_render`，暂停 6s 后停 DisplayLink 省电
- **接受 OpenGL ES 已弃用**的现实（iOS 17/18 仍可用）；预留 `VideoRendering` 协议，日后可换 gpu-next + MoltenVK 路线
- HDR：检测视频 gamma(pq/hlg)，EDR 屏切 colorspace + tone mapping

---

## 4. 播放功能设计（对照 IINA 功能清单 + tmp/player 的 ViewModel 设计）

| 功能 | 实现要点 |
|---|---|
| 格式 | mpv/FFmpeg 全格式（mkv/mp4/avi/wmv/flv/webm/ts/m2ts/mp3/flac…），UTI/打开方式注册 |
| 播放状态机 | `PlayerState`: idle→loading→playing⇄paused→stopping→idle，严格转换约束（参考 IINA `PlayerState.swift`） |
| 轨道系统 | 统一 `Track` 模型（video/audio/sub）；语言级联选择：偏好语言精确→模糊→容器默认→首轨（取自 tmp/player `PlayerViewModel` 策略） |
| 字幕 | libass 渲染（ASS 特效全支持）；双字幕（`sid`+`secondary-sid`，独立延迟/位置/样式）；外挂字幕自动匹配（同名 sidecar → 文件名+语言标签 → 前缀分组+编辑距离，参考 IINA `AutoFileMatcher` 算法重写）；编码 uchardet 自动识别 |
| 音轨 | 多轨切换、外挂音轨、音频延迟 |
| 倍速 | 0.25–4.0 连续 + 常用档位快捷（mpv `speed`） |
| 手势 | 竖滑左半=亮度/右半=音量；横滑 seek（预览时间）；双击播放暂停；双指缩放画面；边缘右滑返回 |
| 播放列表 | mpv 原生 playlist + 自动连播；循环模式（单集/列表/关/随机）；M3U/M3U8 导入导出 |
| 缩略图预览 | 独立解码实例抽帧（低分辨率 preset），LRU 磁盘缓存；进度条拖动同步取图（参考 tmp/player `FrameExtractor` 预热方案） |
| 断点续播 | 逐文件记忆：播放位置 + 上次音轨/字幕轨/外挂字幕（SwiftData `PlaybackHistoryItem`） |
| 其他 | A-B 循环、逐帧步进、截图、章节导航、视频旋转/镜像、音频 EQ、OSD toast 反馈体系 |

---

## 5. 媒体源（MediaSources 包）

统一协议：

```swift
protocol MediaSource {
    func browse(path: String) async throws -> [MediaItem]
    func resolvePlaybackURL(for item: MediaItem) async throws -> URL  // 或 DataStream
    func bookmark(for item: MediaItem) throws -> Data?
}
```

- **Local**：`UIDocumentPickerViewController` + 文件 App 集成（`LSSupportsOpeningDocumentsInPlace`）；security-scoped bookmark 持久化 + stale 自动续期 + 拒绝降级（映射 tmp/player 的 macOS 方案到 iOS）
- **SMB**：AMSMB2（MIT，SMB2/3，活跃维护）；浏览目录树 → 播放走 **随机访问 DataStream → mpv `stream_cb` 自定义协议**（`stream_cb.h`），避免先下载
- **WebDAV**：自研轻量客户端（PROPFIND/GET，URLSession）或引入现有 Swift 库，同样接 stream_cb
- **URL 流**：http(s)/HLS 直接透传 mpv；缓存参数可配（cache 大小/seekable 阈值）
- **入口整合**：App 内文件浏览首页（本地/服务器分 tab）、系统"打开方式"

---

## 6. 系统集成（App Store 体验关键点）

| 能力 | 方案 |
|---|---|
| 画中画 | `AVPictureInPictureController` + `AVPictureInPictureControllerContentSource(AVSampleBufferDisplayLayer)`；需把 mpv 解码帧同时喂一份给 sample buffer 层（iOS 无 libmpv 直出 PiP 的捷径，这是已知难点，排入独立 spike） |
| 后台音频 | Audio Session `.playback` 类别 + 后台模式 `audio`；视频进入后台自动切纯音频播放 |
| 锁屏控制 | `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`（播放/暂停/进度/上下集/倍速） |
| 音频路由 | AirPlay/蓝牙切换监听（`AVAudioSession.routeChangeNotification`） |
| 其他 | 防息屏（`isIdleTimerDisabled`）、 scenePhase 恢复重载、横竖屏与方向锁定、Home Indicator 延迟隐藏 |

---

## 7. 数据层

- **SwiftData**：`PlaybackHistoryItem`（位置/轨道/外挂字幕 bookmark/最后播放时间）、`PlaylistItem`、`SubtitleSettings`（每轨独立样式：字号/描边/背景/延迟/位置）、迁移计划 `VistaPlayerMigrationPlan`
- **UserDefaults**：约 50 项偏好，类型安全 Key 封装 + 默认值字典 + mpv option 声明式映射；Advanced 页允许透传任意 mpv option（逃生舱）
- **缓存**：缩略图 LRU（Cache 目录，系统可回收）；字幕/封面内存缓存

---

## 8. UI 设计（现代深色影院风，源自 tmp/player DesignSystem 适配触屏）

- 纯黑底 + 玻璃拟态控制面板（`.ultraThinMaterial` + 大圆角 + 0.5px 描边），SF Symbols 图标，中英双语（`Localizable.xcstrings`）
- **首页**：最近播放（断点卡片）+ 媒体源网格（本地文件/SMB/WebDAV/添加 URL）
- **播放页**：ZStack = 渲染层 + 字幕层 + 手势层 + 覆盖层（顶部栏/底部控制条自动隐藏 3.5s、侧滑播放列表抽屉、OSD、视频信息 HUD）
- **设置页**：通用/字幕/网络缓存/手势/高级(mpv 透传)/许可证声明

---

## 9. 许可证合规（闭源 + LGPL，上架硬要求）

1. mpv 与 FFmpeg 均 **LGPL 构建**（mpv `-Dgpl=false`，FFmpeg 不加 `--enable-gpl`，剔除 x264 等 GPL 组件）
2. libmpv 以 **动态 .xcframework** 嵌入（满足 LGPL v2.1 §6 可替换要求）
3. App 设置内「开源许可证」页：mpv/FFmpeg/libass 等 license 全文 + 「对应源码获取方式」声明；官网或仓库提供构建脚本
4. **不复制 IINA 任何代码**（GPLv3 与 App Store 冲突），仅借鉴架构与算法思路重写
5. SMB 链路：AMSMB2（MIT）vendor 于 `Packages/AMSMB2`，内嵌 libsmb2（**LGPL-2.1**）以**动态库**产物构建（同 libmpv 策略）；两者的 license 全文与 libsmb2 源码获取方式一并收录进许可证页
6. 其他第三方依赖许可证一并收录

## 10. App Store 上架清单

- `PrivacyInfo.xcprivacy`（UserDefaults/文件时间戳等 required reason API 声明）
- Info.plist：`UIFileSharingEnabled`、`LSSupportsOpeningDocumentsInPlace`、文档类型 UTI 注册、后台模式 audio、本网络使用说明（iOS 14+ 局域网权限 `NSLocalNetworkUsageDescription`）
- ATS：默认收紧，仅 `NSAllowsLocalNetworking` 放开局域网（NAS 上的 http WebDAV 为 IP 直连，无法按域名例外）；公网请求不受影响
- FFmpeg 须显式 `--enable-securetransport`（`--disable-autodetect` 会连带关闭全部 TLS 后端，否则 https/HLS 无法播放）
- 第三方二进制须带调试符号构建并随 xcframework 打包 dSYM（`xcodebuild -create-xcframework -debug-symbols`），归档后 App Store 校验与崩溃符号化才完整
- 审核风险预演：不内置任何版权内容/演示链接；截图与描述不出现第三方影视资源
- TestFlight 内测 → 提审

---

## 11. 里程碑（建议 6 个迭代）

| 里程碑 | 内容 | 验收 |
|---|---|---|
| M1 内核打通 | 交叉编译管线 + MPVController + GLES 渲染 + 播放本地 mp4 | 真机播 mp4/mkv，硬解生效，事件/属性全通 |
| M2 播放核心 | PlayerCore 状态机、轨道系统、字幕（含双字幕/外挂匹配）、倍速、播放列表 | 功能对照 §4 表逐项通过 |
| M3 交互与体验 | 手势体系、控制条/OSD、缩略图预览、断点续播、设置页 | 真机体验走查 |
| M4 媒体源 | Local/SMB/WebDAV + stream_cb 播放 | 局域网 SMB 直接播放 mkv 可拖动 seek |
| M5 系统集成 | PiP、后台音频、NowPlaying、打开方式 | 后台/PiP/锁屏控制全通 |
| M6 上架 | 本地化打磨、隐私清单、许可证页、TestFlight、提审材料 | 通过 App Review |

## 12. 风险与应对

| 风险 | 等级 | 应对 |
|---|---|---|
| 依赖交叉编译（FFmpeg/libass 依赖链长） | 高 | M1 只做最小链路；复用社区 cross file；失败回退方案：AVPlayer 双内核兜底 mp4/HLS |
| OpenGL ES 弃用 | 中 | 渲染层抽象为协议；跟踪 MoltenVK/gpu-next 路线 |
| PiP 需帧数据双路输出 | 中 | 独立 spike；最坏情况 PiP 期切 AVPlayer 重载当前位置 |
| LGPL 合规细节 | 中 | §9 逐条落实，必要时咨询法务 |
| SMB 流式 seek 性能 | 中 | stream_cb 层加读缓存；mpv cache 参数调优 |
| 审核 4.x（版权/功能单薄） | 低-中 | 无内置内容、强调文件管理+播放器工具属性 |

---

## 执行步骤（本计划获批后）

1. 将本方案落盘为 `docs/TECHNICAL_DESIGN.md`（仓库内文档，中英以中文为准）
2. 搭建 Packages 模块化骨架（MPVCore/PlayerKit/MediaSources/DesignSystem）并删除模板代码（ContentView/Item）
3. 按 M1 开始：编写 `Vendor/scripts/build-mpv-ios.sh` 交叉编译管线
