# AGENTS.md — VistaPlayer

> 本文件面向 AI 编码代理，假设读者对本项目一无所知。项目文档与代码注释以**中文**为准。

## 1. 项目概览

VistaPlayer 是一套面向 Apple 平台的**闭源、计划上架 App Store** 的媒体播放器，本仓库内包含三个部分：

| 部分 | 位置 | 说明 |
|---|---|---|
| **iOS App**（主产品） | `code/VistaPlayer/` | iOS 17+（iPhone 优先、iPad 适配），libmpv 内核全格式播放器 |
| **watchOS App** | 仓库根目录 | watchOS 10+ 独立手表播放器（`WKWatchOnly = YES`），AVPlayer 内核 |
| **Mac 配套服务端** | `scripts/vistaplayer-server.py` | 在 Mac 上运行的 HTTP 文件服务器，供 Watch App 浏览/下载媒体文件 |

产品卖点：全格式播放（mpv/FFmpeg）+ ASS 特效字幕 + 局域网 SMB/WebDAV 媒体源 + 手势体系 + 断点续播 + PiP/后台音频（iOS）；Watch 端走「Mac HTTP Server → Watch URLSession 下载」架构。

**明确不做**：yt-dlp 在线抓取、BT/磁力下载、DRM 内容（审核风险）。

## 2. 仓库结构

```
.                                  # git 仓库根（当前仅 1 个 initial commit）
├── VistaPlayer.xcodeproj/         # watchOS 工程（iOS container + Watch App 两个 target）
├── VistaPlayer Watch App/         # watchOS 应用源码（无 SPM 分包，全部在 App target 内）
├── scripts/vistaplayer-server.py  # Mac HTTP 服务端（Watch App 的数据来源）
├── .trae/documents/watch-port-plan.md  # watchOS 移植设计方案（⚠️ 见 §8 的时效性说明）
└── code/VistaPlayer/              # iOS 工程（完整产品，含 SPM Packages）
    ├── VistaPlayer.xcodeproj/     # scheme：VistaPlayer（及各本地包 scheme）
    ├── VistaPlayer/               # App 层源码（SwiftUI Views / SystemIntegration / Models）
    ├── Packages/                  # 6 个本地 SPM 包（见 §3）
    ├── Vendor/                    # libmpv 交叉编译管线（scripts/build-mpv-ios.sh）
    ├── docs/                      # TECHNICAL_DESIGN.md / TEST_PLAN.md / TEST_REPORT.md
    ├── marketing/                 # App Store 素材（Python/Pillow 截图生成脚本、官网页面）
    └── tmp/                       # 参考源码克隆（mpv/iina/vlc 等，.gitignore 排除）
```

重要文档（改动相关功能时应同步更新）：

- `code/VistaPlayer/docs/TECHNICAL_DESIGN.md` — iOS 架构与合规设计（权威文档）
- `code/VistaPlayer/docs/TEST_PLAN.md` — 248 条测试用例库（FUNC/UI/E2E/ERR/NF 前缀编号）
- `code/VistaPlayer/docs/TEST_REPORT.md` — 最近一次测试执行报告与已修复缺陷清单
- `.trae/documents/watch-port-plan.md` — watchOS 移植设计方案

## 3. 技术栈与模块划分

### iOS App（`code/VistaPlayer/`）

- **播放内核**：libmpv（LGPL v2.1 构建）+ FFmpeg + libass + VideoToolbox 硬解，OpenGL ES 渲染（接受 GLES 已弃用的现实，预留抽象协议）
- **架构**（借鉴 IINA 三层模型，**不复制 IINA 任何代码**，GPLv3 与 App Store 冲突）：UI 层（SwiftUI）→ 播放核心层（PlayerCore 状态机/EventBus/PlaybackInfo）→ 桥接层（MPVController，libmpv C API 唯一封装点）→ 渲染层（CAEAGLLayer + mpv_render_context）
- **铁律**：UI 层只与 PlayerCore 交互，从不直接碰 mpv
- **数据层**：SwiftData（播放历史 `PlaybackHistoryItem`）、UserDefaults（约 50 项偏好，声明式映射到 mpv option）、Keychain（服务器密码，**SwiftData 中禁止落明文密码**）
- **本地化**：`Localizable.xcstrings`，中文（zh-Hans）+ 英文（en）双语

SPM 本地包（`code/VistaPlayer/Packages/`，swift-tools 5.9）：

| 包 | 职责 | 平台 |
|---|---|---|
| `PlayerKit` | 播放核心：状态机、播放列表、轨道模型/语言级联选择、字幕匹配、LoopMode、缩略图缓存、AppSettings | iOS 17 / macOS 14 |
| `MPVCore` | MPVController（libmpv 唯一封装）、GLES 渲染、抽帧、stream_cb 桥接；依赖 MPVBridge + PlayerKit | iOS 17 |
| `MPVBridge` | libmpv 的 SPM 二进制包装（binaryTarget，符号链接到 `Vendor/xcframeworks/MPVBridge.xcframework`） | — |
| `MediaSources` | Local / SMB（AMSMB2 + vpsmb:// stream_cb）/ WebDAV（自研 PROPFIND）统一 `MediaSource` 协议 | iOS 17 / macOS 14 |
| `AMSMB2` | vendor 的 AMSMB2（MIT）+ 内嵌 libsmb2（LGPL-2.1），**动态库**产物 | iOS 17 / macOS 14 |
| `DesignSystem` | 深色影院风组件库（玻璃拟态面板、OSD toast、DSColor） | iOS 17 / macOS 14 |

### watchOS App（仓库根目录）

- 内核 **AVPlayer**（原生格式 mp4/mov/m4v/mp3/m4a/aac/wav）+ `FLACAudioPlayer`（AVAudioEngine 兜底 FLAC/OGG/Opus 等，fallback 上倍速固定 1.0×）
- 数据获取：`WatchFileDownloadManager` 经 URLSession 从 Mac HTTP 服务端下载文件到沙盒（**不走 WatchConnectivity**，与 watch-port-plan.md 的原始设计不同）
- 持久化：JSON 文件（历史记录 `WatchHistoryStore`）+ UserDefaults（设置），不用 SwiftData
- 主界面：`WatchRootView` 4 Tab（播放 `WatchHomeView` 品牌行+继续播放 Hero+最近播放极简列表 / 媒体库 `WatchLibraryView` 搜索+过滤+排序 / 下载 / 设置），复刻 iOS「TabView + fullScreenCover 播放器」结构，视觉为汽水音乐式极简深色风（无重卡片边框，留白+细分隔线+排版层级）；配色常量在 `Models/WatchTheme.swift`（1:1 复刻 iOS DSColor，品牌橙 #FF8A00）
- 播放列表：`WatchPlaylistStore` 已接通 UI —— 播放器 ⏮⏭ 切歌、播完自动连播（默认列表循环，联动 shuffle/loopMode）、播放模式三合一按钮（列表循环→随机→单曲，图标+控制栏下方小字标明当前模式）、队列面板 `Views/WatchQueueView.swift`、NowPlaying 上下首命令；±15s 快进退在队列面板，表冠 seek 保留，进度条支持拖动 seek。连播防护：自然播完的文件断点清零（下次点播/环绕重播从头开始）、起播断点在结尾（≥95% 或尾 5s）钳制为 0、连续 3 首「秒切」（相邻 ended 间隔 <3s）熔断停止连播 —— 三者共同防止「断点停在结尾 → 起播即 ended → 连锁跳过 → loop.all 环绕」死循环
- 锁屏后台播放：音频文件退出播放页（垂腕/返回）继续播放（`backgroundAudioEnabled` 开关，关闭时联动停用音频会话）；后台连播直接换流不弹 UI；重新点进同一文件直接接管不重开；视频退出即停
- 下载目录：`Documents/Downloads/{Audio,Video,Other}` 按扩展名自动归档 + manifest 完整性校验；下载完成经 `onTaskCompleted → refreshLocalFiles → playlist 重建` 自动更新所有列表
- 代码按职责分目录：`PlayerCore/`、`Models/`、`Storage/`（存储配额 + 完整性校验）、`SystemIntegration/`（NowPlaying/音频会话/下载）、`Views/`，类名统一 `Watch` 前缀
- 部署目标 watchOS 10.0，Swift 5，`WKWatchOnly = YES`，后台模式含 audio，ATS 仅放开 `NSAllowsLocalNetworking`

## 4. 构建与运行

### Watch App

```bash
# 列出 scheme
xcodebuild -list -project VistaPlayer.xcodeproj
# 构建（scheme：VistaPlayer Watch App；target 有 VistaPlayer=watchapp2-container 和 VistaPlayer Watch App）
xcodebuild -project VistaPlayer.xcodeproj -scheme "VistaPlayer Watch App" \
  -destination 'platform=watchOS Simulator,name=Apple Watch Ultra 2 (49mm)' build
```

### iOS App

```bash
# MPVBridge.xcframework 若缺失（被 .gitignore 排除，>100MB 不入库），需先重建：
#   cd code/VistaPlayer && Vendor/scripts/build-mpv-ios.sh
# （交叉编译 FFmpeg/libass/libplacebo/mpv，产物在 Vendor/xcframeworks/，
#   Packages/MPVBridge/MPVBridge.xcframework 是指向它的符号链接）

xcodebuild -project code/VistaPlayer/VistaPlayer.xcodeproj -scheme VistaPlayer \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' build
```

### Mac 服务端

```bash
python3 scripts/vistaplayer-server.py ~/Movies --port 8000
# 然后在 Watch App 设置页输入 Mac 的局域网 IP 与端口，即可浏览/下载/播放
```

### 营销素材（App Store 截图生成）

```bash
cd code/VistaPlayer/marketing
python3 -m venv .venv && .venv/bin/pip install pillow   # 已存在的 venv 可直接复用
.venv/bin/python generate.py    # 生成 6 页 × 中英 × 3 设备 = 36 张 PNG 到 output/
```

## 5. 测试

### 自动化测试（SPM 包，XCTest）

```bash
# 纯逻辑包，macOS 上即可跑：
swift test --package-path code/VistaPlayer/Packages/PlayerKit      # 50 用例
swift test --package-path code/VistaPlayer/Packages/MediaSources   # 22 用例
swift test --package-path code/VistaPlayer/Packages/DesignSystem   # 3 用例
# MPVCore 需 iOS 模拟器 + MPVBridge.xcframework 存在（真实 libmpv 集成测试）：
xcodebuild test -project code/VistaPlayer/VistaPlayer.xcodeproj -scheme MPVCore \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

### 测试策略要点

- 用例库：`code/VistaPlayer/docs/TEST_PLAN.md`，248 条，编号规则 `{FUNC|UI|E2E|ERR|NF}-{模块}-{序号}`，优先级 P0（发布前 100% 通过）/P1/P2
- 纯逻辑层（状态机、循环模式、轨道级联、字幕匹配、设置映射）全量自动化；SMB/WebDAV 解析层可自动化，连通性需真实测试服务器（Samba / `bytemark/webdav` Docker）
- **App 层（约 4100 行 Views/AppModel/SystemIntegration）当前无测试 target** —— 已知基建缺口；手势、PiP、音频中断、方向旋转必须真机手动验证（模拟器手势注入不可信）
- Watch App 无任何测试 target
- 非功能测试用 Instruments（Leaks/Time Profiler），重点关注 mpv 实例生命周期、stream_cb 线程、GLES 后台调用（后台任何 GLES 调用会被系统杀死）

## 6. 代码规范与约定

- **注释与文档用中文**，命名用英文；沿用现有文件头注释风格（`//  VistaPlayerApp.swift` + 职责说明块）
- Swift 5，SwiftUI 为主 + 少量 UIKit 桥接（`UIViewRepresentable`）；watchOS 代码用 `Watch` 前缀
- 状态机严格约束转换（`PlayerState.allowedTransitions`，非法转换抛错）；播放状态经 EventBus（NotificationCenter → Combine）分发
- 提交 PR/改动时：功能语义变化需同步 `docs/TECHNICAL_DESIGN.md`；测试行为需对照 `docs/TEST_PLAN.md` 的用例编号
- AMSMB2/libsmb2 为 vendor 代码，**不要改动其上游源码**；如需调整先评估升级路径

## 7. 安全与合规（上架硬要求，改动时不得破坏）

- **LGPL 合规**：mpv（`-Dgpl=false`）与 FFmpeg（不加 `--enable-gpl`，剔除 x264 等 GPL 组件）均 LGPL 构建；libmpv 与 libsmb2 均以**动态库/xcframework** 嵌入（满足 LGPL v2.1 §6 可替换要求）；许可证全文在 `code/VistaPlayer/VistaPlayer/Resources/Licenses/`
- **不复制 IINA 任何代码**（GPLv3），仅借鉴架构与算法思路重写
- 密码只存 Keychain（`KeychainHelper`）；历史记录唯一键须剔除 URL 内嵌凭证
- `PrivacyInfo.xcprivacy` 隐私清单必须随 required-reason API 使用同步更新
- ATS：仅 `NSAllowsLocalNetworking` 放开局域网，公网不受影响
- Wi-Fi 上传服务端必须做路径穿越校验（拒绝 `../`）与安全码验证
- 审核红线：不内置任何版权内容/演示链接；FFmpeg 须 `--enable-securetransport` 否则 https/HLS 无法播放

## 8. 注意事项与已知坑

- **`.trae/documents/watch-port-plan.md` 与现状有出入**：该文档设计的 iPhone 代理 + WatchConnectivity 架构未采用；实际 Watch App 实现为「Mac HTTP Server（`scripts/vistaplayer-server.py`）→ URLSession 下载」架构。以代码为准
- 根目录 `.gitignore` 忽略了 `Packages/`、`build/`、`Vendor/xcframeworks/` 等路径，且 git 历史仅 1 个 initial commit —— `code/VistaPlayer/` 大部分内容尚未入库
- `Packages/MPVBridge/MPVBridge.xcframework` 是符号链接；clone 后若指向的 `Vendor/xcframeworks/` 不存在，MPVCore 与 iOS App 无法编译
- Watch App 源码中保留了大量「踩坑注释」（如 `fullScreenCover(item:)` 避免 @State 快照竞争、watchOS FLAC 倍速不可用），删除前先理解原因
- 参考源码（mpv/iina/vlc 克隆）在 `code/VistaPlayer/tmp/`，仅供本地查阅，不入库
