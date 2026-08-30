# VistaPlayer for watchOS — 完整技术开发方案

> 目标：将 iOS VistaPlayer 的核心播放体验复刻到 watchOS，针对平台特性做深度适配，满足 App Store 上架规范。
> 参考工程：`code/VistaPlayer/`（iOS VistaPlayer 源码 + 6 个 SPM Package + libmpv 交叉编译管线）
> 当前状态：watch 工程仅 2 个模板文件（ContentView.swift / VistaPlayerApp.swift），watchapp2-container 类型

---

## 0. 可行性前置分析（最关键）

### 0.1 为什么不能直接搬运 libmpv

| iOS libmpv 依赖 | watchOS 可用性 | 影响 |
|---|---|---|
| EAGL / OpenGL ES 渲染上下文 | ❌ watchOS 10+ 已废弃，无 `CAEAGLLayer` | VideoRenderView / GLESVideoRenderer 不可用 |
| mpv_render_context (OpenGL API) | ❌ 需要 GL 上下文 | MPVPlaybackEngine 渲染链路完全断裂 |
| VideoToolbox 硬解 (videotoolbox-copy) | ⚠️ watchOS 支持但 libmpv ios-gl 互操作路径不同 | 需独立交叉编译验证 |
| libass 字幕渲染 | ❌ 依赖 CoreText font provider 在 iOS 可行但 watchOS 需重新验证 | ASS 特效字幕无法直接用 |
| GLESVideoRenderer / PiPController | ❌ 依赖 EAGL + AVSampleBufferDisplayLayer | PiP 不可能（watchOS 无 PiP） |

**结论：watchOS 必须使用 AVPlayer（+ AVAudioEngine 兜底音频格式）作为播放内核。** 整个 MPVCore + MPVBridge + GLES 渲染层不可复用，PlayerCore 需基于 AVPlayer 重写。

### 0.2 哪些 iOS 模块可以 / 不能复用

| iOS 模块 | 代码量 | watchOS 复用性 | 说明 |
|---|---|---|---|
| WiFiUploadServer + UploadSession | ~350 行 | ✅ **完全可复用** | 纯 Network.framework，不依赖 UIKit/EAGL |
| DesignSystem (DSColor/OSDManager) | ~3 文件 | ⚠️ 需适配 | DSColor 可复用，GlassPanel/OSDToast UI 组件需 watch 版本 |
| AudioSessionManager | ~90 行 | ✅ 基本可复用 | AVAudioSession 在 watchOS 可用，回调机制相同 |
| KeychainHelper | — | ✅ 可复用 | Security.framework 跨平台 |
| PlaybackHistoryItem + HistoryStore | ~100 行 | ⚠️ 需简化 | SwiftData 在 watchOS 可用但建议换 UserDefaults + JSON 更轻量 |
| RemoteServer / RemoteServerStore | ~128 行 | ❌ 不可复用 | SMB/WebDAV 在 watchOS 不现实（无 App 背景网络） |
| PlayerKit (PlayerCore/PlaybackInfo/...) | ~250+ 行 | ❌ **完全不可复用** | 设计上绑定 libmpv 事件/属性；PlayerCore 需 AVPlayer 重写 |
| MPVCore (MPVController/MPVPlaybackEngine) | ~8 文件 | ❌ **完全不可复用** | libmpv C API 绑定 + GLES 渲染 |
| PiPController | ~490 行 | ❌ 完全不可用 | watchOS 无 PiP |
| LocalSource / SMB/WebDAV Source | MediaSources 包 | ⚠️ 仅 LocalSource 可简化复用 | SMB/WebDAV 浏览/播放在 watch 不现实 |
| ThumbnailExtractor / ThumbnailCache | ~MPVCore | ❌ 不可复用 | 独立 mpv 实例抽帧；watch 用 AVAssetImageGenerator 替代 |
| Gesture 体系 (亮度/音量/zoom) | PlayerView 手势 | ⚠️ 需改造 | 屏幕不同，Digital Crown 替代音量条 |
| OrientationController | — | ❌ 不可用 | watchOS 无横竖屏概念 |
| PiPContainerView | — | ❌ 不可用 | watchOS 无 PiP |
| VideoRenderView | — | ❌ 不可用 | EAGL 依赖 |

### 0.3 功能可行性矩阵

| iOS 功能 | watchOS 可行性 | 替代方案 |
|---|---|---|
| 视频播放（mp4/m4v/mov） | ✅ 完全支持 | AVPlayer |
| 视频播放（mkv/avi/flv/webm/ts/m2ts/vob/3gp） | ⚠️ 部分支持 | AVPlayer 原生容器有限；**必须 iPhone 代理转码**（H.264/HLS 实时转码）后通过 WatchConnectivity 或本地 HTTP 服务提供 |
| 音频播放（mp3/m4a/aac/wav） | ✅ 完全支持 | AVPlayer |
| FLAC/OGG/Opus/APE/WMA 音频 | ⚠️ 部分支持 | FLAC 用 AVAudioEngine + FLACDecoder；其余 AVPlayer 原生支持有限，需代理转码 |
| 断点续播 | ✅ 可支持 | UserDefaults + JSON 持久化位置 |
| 播放历史 | ✅ 可支持 | UserDefaults + JSON |
| 倍速播放（0.5×–2.0×） | ✅ AVPlayer 原生支持 | rate 属性 |
| 手势 seek | ✅ 可支持 | 进度条 + Digital Crown 精细 seek |
| 亮度/音量手势 | ⚠️ 需改 | 亮度 watch 由系统管；音量用 Digital Crown |
| 双指缩放 | ❌ 不可行 | watch 屏幕小，缩放无意义 |
| ASS 外挂字幕 | ❌ 不可行 | libass 不可用；可考虑 iPhone 代理硬烧字幕后转码播放 |
| 多音轨切换 | ⚠️ AVPlayer 原生支持 | 但需代理转码时保留多轨或用户选轨后再烧录 |
| 多字幕轨切换 | ⚠️ AVPlayer 原生支持 | 同上 |
| 缩略图预览（进度条拖动） | ❌ 不可行 | watch 性能不足以实时抽帧 |
| PiP | ❌ 平台不支持 | — |
| 画中画 | ❌ 平台不支持 | — |
| 后台音频 | ✅ watchOS 10+ 支持 | audio 后台模式 + AVAudioSession.playback |
| 锁屏/控制中心 | ⚠️ 有限 | NowPlaying 在 watch 锁屏显示有限的控制 |
| 本地文件播放 | ⚠️ 有限 | watch 沙盒容量小，大文件需 iPhone 代理 |
| Wi-Fi 上传到 iPhone | ✅ 完全可行 | WiFiUploadServer 可直接复用到 iPhone 伴侣 App |
| 文件从 iPhone → watch | ✅ WCSession.transferFile | WatchConnectivity |
| SMB 服务器浏览 | ❌ 不现实 | watchOS 后台网络受限；**iPhone 代理**：iPhone 连接 SMB，提供 HTTP/HLS 流给 watch |
| WebDAV 服务器浏览 | ❌ 不现实 | 同上，iPhone 代理 |
| HLS 网络流 | ✅ AVPlayer 原生支持 | 直接传 URL |
| 文件 App / 隔空投送 | ❌ watchOS 不支持 | 通过 iPhone 伴侣 App 导入 → 传输到 watch |

### 0.4 核心架构决策

**双层架构：iPhone 代理 + watch 原生播放器**

```
┌─ iPhone 伴侣 App ─────────────────────────────────────────┐
│  复用 WiFiUploadServer（Wi-Fi 上传入口）                      │
│  复用 SMB/WebDAV 浏览（RemoteServerStore 适配）               │
│  文件转码管线（ffmpeg/AVAssetExportSession → HLS/MP4）        │
│  WCSession 文件传输（transferFile → watch）                   │
│  WCSession 命令代理（iPhone 执行网络请求 → 回传给 watch）      │
└───────────────────────────────────────────────────────────┘
         │ WatchConnectivity (WCSession)
         │ transferFile / sendMessage / currentComplicationInfo
         ▼
┌─ Watch App（VistaPlayer Watch App）─────────────────────────┐
│  AVPlayer-based PlayerCore（重写，参考 iOS PlayerCore 接口）   │
│  本地文件浏览（沙盒 + WatchConnectivity 落地）                  │
│  断点续播 + 历史记录（UserDefaults + JSON）                    │
│  NowPlaying 控制中心（MPRemoteCommandCenter）                  │
│  watchOS 原生 UI（HomeView / PlayerView / BrowserView）        │
│  Digital Crown seek / 手势控制                                 │
└─────────────────────────────────────────────────────────────┘
```

**为什么选双层架构**：
1. 覆盖了最多的功能（iPhone 做重活，watch 做播放和轻交互）
2. 避开 watchOS 的平台限制（无 SMB 客户端、无 PiP、无 libass、视频解码能力有限）
3. WatchConnectivity 是 Apple 官方机制，稳定、符合审核规范
4. 现有 iOS WiFiUploadServer 直接复用

---

## 1. 项目架构设计

### 1.1 代码组织

不使用共享 SPM Package（iOS 的 Packages 依赖 libmpv / PlayerKit 中 libmpv 特定代码），watch App 作为独立 target，代码组织在 watch App 目录下按职责分层：

```
VistaPlayer Watch App/
├── App/
│   ├── VistaPlayerApp.swift              # App 入口
│   └── WatchAppModel.swift               # App 层装配（替代 iOS AppModel）
├── PlayerCore/                           # ⭐ AVPlayer-based 播放核心
│   ├── WatchPlayerCore.swift             # PlayerCore 状态机（参考 iOS PlayerCore 接口）
│   ├── WatchPlaybackInfo.swift           # @Published 播放状态
│   ├── WatchPlayerState.swift            # 状态枚举
│   ├── WatchEventBus.swift               # 事件分发（NotificationCenter → Combine）
│   ├── WatchTrack.swift                  # 音/视频/字幕轨模型
│   └── WatchAudioPlayer.swift            # FLAC/OGG 等格式 fallback（AVAudioEngine）
├── Models/
│   ├── WatchPlaybackHistoryItem.swift    # 历史记录模型（SwiftData 或 JSON）
│   ├── WatchTrack.swift                  # 播放列表项
│   └── WatchAppSettings.swift            # App 偏好（UserDefaults）
├── Sync/                                 # ⭐ iPhone ↔ watch 数据同步
│   ├── WatchConnectivityManager.swift    # WCSession 管理（两端通信）
│   ├── WatchFileTransfer.swift           # 文件落地 + 进度
│   └── WatchSyncMessage.swift            # 消息类型定义（代理命令/状态广播）
├── SystemIntegration/
│   ├── WatchNowPlayingController.swift   # 锁屏/控制中心（MPRemoteCommandCenter）
│   └── WatchAudioSessionManager.swift    # AVAudioSession 管理（后台音频）
├── Views/
│   ├── WatchRootView.swift               # 根导航
│   ├── WatchHomeView.swift               # 最近播放 + 快速打开
│   ├── WatchPlayerView.swift             # 播放页（AVPlayerLayer + 控制条）
│   ├── WatchLocalBrowserView.swift       # 本地文件浏览（watch 沙盒）
│   ├── WatchPlaylistView.swift           # 播放列表
│   ├── WatchHistoryView.swift            # 播放历史
│   ├── WatchSettingsView.swift           # 设置
│   ├── WatchSyncStatusView.swift         # iPhone 连接状态
│   └── Components/
│       ├── CrownProgressScrubber.swift   # Digital Crown 驱动的进度条
│       ├── OSDToast.swift                # OSD 反馈
│       └── CompactTrackList.swift        # 紧凑轨道选择器
├── Resources/
│   ├── Assets.xcassets/                  # App Icon, AccentColor
│   └── PrivacyInfo.xcprivacy             # 隐私清单
└── VistaPlayer Watch App.entitlements    # 无特殊 entitlement（不碰 iCloud/App Group）
```

### 1.2 iPhone 伴侣 App 架构

**不新建 target** — 复用 iOS target（VistaPlayer，当前为 `watchapp2-container` 类型）。iPhone 伴侣功能作为该 target 的扩展视图/功能：

```
VistaPlayer (iOS target, watchapp2-container)
├── 已有 App 代码 + 新增：
│   ├── Sync/
│   │   ├── PhoneConnectivityManager.swift   # WCSession 管理
│   │   └── PhoneFileReceiver.swift          # 接收 watch 发来的文件
│   ├── Views/
│   │   └── PhoneWatchPanelView.swift         # iPhone 侧 watch 管理面板
│   └── MediaSourceAgent/                    # SMB/WebDAV/转码代理
│       ├── ProxyStreamService.swift         # 本地 HTTP 服务（watch 可访问）
│       └── TranscodeEngine.swift            # AVAssetExportSession / ffmpeg 转码
└── Info.plist（保持 watchapp2-container 配置）
```

> **注意**：iOS target 当前是 `watchapp2-container` 类型，不能有源码。需要改为普通 `application` 类型（历史已验证可行），或者新建一个 companion iOS target。

### 1.3 数据流向

**场景 1：从 iPhone 上传文件到 watch 播放**
```
iPhone（WiFiUploadServer）接收文件
  → WCSession.transferFile(file:metadata:) 推送到 watch
  → watch WatchFileTransfer.handleReceived(file:) 落地到 Documents/
  → WatchLocalBrowserView 自动刷新列表
  → 用户点击 → WatchPlayerCore.open(url:) → AVPlayer 播放
```

**场景 2：从 SMB 服务器播放（iPhone 代理）**
```
watch 发送 Command.browseSMB(host:share:path:) → iPhone
iPhone（AMSMB2）浏览目录 → 发 MediaItem[] 回 watch
watch 显示 RemoteBrowserView
用户点击文件 → watch 发送 Command.openRemote(url:) → iPhone
iPhone（AMSMB2 + stream_cb）读文件 → 本地 HTTP 服务（127.0.0.1:xxxx）提供 HLS/MP4 流
watch AVPlayer 连接 http://<iphone-address>:xxxx/stream.m3u8 播放
```

**场景 3：断点续播**
```
WatchPlayerCore 每 5s 落盘 → WatchPlaybackHistoryItem（JSON/UserDefaults）
用户重新打开 → WatchAppModel 读上次位置 → seek(to:) → 播放
```

---

## 2. 功能模块划分

### 2.1 Phase 1 — 本地播放核心（MVP）

| 模块 | 职责 | 工作量 |
|---|---|---|
| **WatchPlayerCore** | AVPlayer 状态机、play/pause/seek、倍速、轨道切换 | 中（~200 行，参考 iOS PlayerCore 接口设计） |
| **WatchPlaybackInfo** | @Published position/state/duration/tracks/speed | 小（~60 行） |
| **WatchEventBus** | NotificationCenter → Combine 事件分发 | 小（~40 行） |
| **WatchPlayerView** | AVPlayerLayer 渲染 + 控制条 + Digital Crown seek | 中（~300 行） |
| **WatchLocalBrowserView** | FileManager 浏览 Documents/ 目录 | 小（~100 行） |
| **WatchConnectivityManager** | WCSession activate、状态监控 | 中（~150 行） |
| **WatchFileTransfer** | transferFile 接收/落地/进度 | 小（~80 行） |
| **WatchHistoryView + Model** | JSON 存储的历史记录 | 中（~150 行） |

**验收标准**：
- ✅ iPhone 用文件管理器将 mp4 文件放入 watch App Documents（通过 WCSession）
- ✅ watch 浏览并点击文件 → 播放
- ✅ 播放中 pause/resume/seek/倍速 全通
- ✅ 退出后重新打开 → 断点恢复
- ✅ 锁屏显示 NowPlaying 信息 + 基本控制

### 2.2 Phase 2 — iPhone 代理（扩展网络能力）

| 模块 | 职责 | 工作量 |
|---|---|---|
| **ProxyStreamService** | iPhone 本地 HTTP 服务，代理 SMB/WebDAV 文件给 watch | 大（~400 行，参考 WiFiUploadServer 模式） |
| **TranscodeEngine** | ffmpeg / AVAssetExportSession → HLS 转码 | 大（复杂） |
| **PhoneConnectivityManager** | iPhone 侧 WCSession delegate | 中（~200 行） |
| **CommandAgent** | 处理 watch 发来的 browse/open 请求 → 执行 → 回传 | 中（~150 行） |

**验收标准**：
- ✅ iPhone 添加 SMB 服务器 → watch 能浏览目录（Command.browseSMB）
- ✅ watch 点击远端文件 → iPhone 代理转码/流式转发 → watch AVPlayer 播放
- ✅ HLS 直播 URL 直接在 watch 播放

### 2.3 Phase 3 — 系统集成与体验打磨

| 模块 | 职责 | 工作量 |
|---|---|---|
| **WatchNowPlayingController** | MPRemoteCommandCenter 远程指令 | 中（~120 行，参考 iOS NowPlayingController 模式） |
| **WatchAudioSessionManager** | 后台音频、中断处理 | 小（~90 行） |
| **WatchAppSettings** | UserDefaults 偏好 | 小（~80 行） |
| **WatchSettingsView** | 设置页 UI | 小（~120 行） |
| **WatchPlaylistView** | 播放列表 UI | 小（~100 行） |

---

## 3. 跨平台适配策略

### 3.1 PlayerCore 重写策略

iOS PlayerCore 与 libmpv 深度绑定（事件枚举、轨道模型、seek 命令都走 mpv C API）。watch 版完全重写，**但保持接口签名一致**以便理解和迁移：

| iOS PlayerCore API | watch WatchPlayerCore 实现 |
|---|---|
| `core.open(urls:startIndex:)` | `AVPlayer(url:)` + `AVPlayerLayer` + KVO 观察 |
| `core.togglePause()` | `player.isPlaying ? player.pause() : player.play()` |
| `core.seek(to:)` | `player.seek(to:duration:)` |
| `core.seek(by:)` | 计算 targetTime → seek |
| `core.setSpeed(_:)` | `player.rate =` |
| `core.selectAudioTrack(id:)` | 遍历 `player.currentItem?.tracks` → 设置 `AVMutableComposition` 或 `AVPlayerItem.trackAssociations` |
| `core.selectSubtitle(id:)` | 同上 + legible `AVPlayerItemAccessibility` |
| `core.info.$position` | Timer 每 0.5s 取 `player.currentTime()` |
| `core.info.$state` | KVO `player.timeControlStatus` |
| `core.info.$audioTracks` | `player.currentItem?.tracks.filter(\.mediaType == .audio)` |
| `core.eventBus.events` | NotificationCenter：`.fileLoaded` / `.endFile` / `.error` |

### 3.2 AVPlayer vs libmpv 格式支持差异

| 格式 | AVPlayer 原生 | watchOS 可用 | libmpv | 策略 |
|---|---|---|---|---|
| MP4 (H.264/H.265) | ✅ | ✅ | ✅ | 直接 AVPlayer |
| MOV | ✅ | ✅ | ✅ | 直接 AVPlayer |
| M4V | ✅ | ✅ | ✅ | 直接 AVPlayer |
| MKV | ❌ | ❌ | ✅ | **iPhone 代理转码 → HLS** |
| AVI | ❌ | ❌ | ✅ | 同上 |
| FLV | ❌ | ❌ | ✅ | 同上 |
| WebM | ❌ | ❌ | ✅ | 同上 |
| TS/M2TS | ⚠️ 部分 | ⚠️ | ✅ | 测试可用性，不行则转码 |
| 3GP | ⚠️ 部分 | ⚠️ | ✅ | 测试可用性 |
| MP3 | ✅ | ✅ | ✅ | 直接 AVPlayer |
| M4A/AAC | ✅ | ✅ | ✅ | 直接 AVPlayer |
| WAV | ✅ | ✅ | ✅ | 直接 AVPlayer |
| FLAC | ❌ | ❌ | ✅ | **AVAudioEngine + FLACDecoder** 或代理转码 |
| OGG/Opus | ❌ | ❌ | ✅ | 代理转码 |
| WMA | ❌ | ❌ | ✅ | 代理转码 |
| APE | ❌ | ❌ | ✅ | 代理转码 |
| HLS (m3u8) | ✅ | ✅ | ✅ | 直接 AVPlayer |

### 3.3 SPM Package 依赖策略

**不共享 Package**，但可以参考 iOS 的 Package 设计模式。watch App 自身直接包含代码文件，不创建 SPM 包（简单、减少编译负担）。

| iOS Package | watch 等效 | 是否创建新 Package |
|---|---|---|
| PlayerKit | WatchPlayerCore（直接放 App 源码目录） | ❌ 不 |
| DesignSystem | OSDToast/DSColor 直接内嵌 | ❌ 不 |
| MediaSources | 不引入（LocalSource 直接在 App 层用 FileManager） | ❌ 不 |
| MPVCore | 完全不存在（用 AVPlayer） | ❌ 不 |
| MPVBridge | 不存在 | ❌ 不 |

### 3.4 现有代码复用清单

| 复用内容 | 来源 | 目标 | 方式 |
|---|---|---|---|
| WiFiUploadServer + UploadSession | iOS SystemIntegration/ | iPhone 伴侣 App | **直接拷贝**（纯 Network.framework） |
| AudioSessionManager | iOS SystemIntegration/ | watch SystemIntegration/ | **拷贝 + 修改**（去掉 UIKit 依赖） |
| NowPlayingController 设计模式 | iOS SystemIntegration/ | watch SystemIntegration/ | **参考重写**（MPRemoteCommandCenter 在 watch 可用） |
| KeychainHelper | iOS SystemIntegration/ | 两端 | **直接拷贝**（Security.framework） |
| RemoteServer / RemoteServerStore 设计 | iOS Models/ | iPhone 伴侣 App | **直接拷贝** |
| SMBStreamAdapter + SMBEndpointCache | iOS SystemIntegration/ | iPhone 伴侣 App | **直接拷贝**（ProxyStreamService 用） |
| SettingsView 布局模式 | iOS Views/ | watch Views/ | **参考重写**（Form 结构，控件缩小） |
| HomeView 空状态设计 | iOS Views/ | watch Views/ | **参考重写** |

---

## 4. 数据同步机制

### 4.1 WatchConnectivity 通信协议

```swift
// Sync/WatchSyncMessage.swift

enum SyncMessage {
    // watch → iPhone 请求
    case browseLocal                    // 浏览 iPhone 本地（Documents/）
    case browseSMB(host: String, share: String, path: String)
    case browseWebDAV(baseURL: String, path: String)
    case openRemote(url: String, transcode: Bool)   // 请求打开远端文件
    case ping                           // 连接测试
    
    // iPhone → watch 响应
    case browseResult(items: [MediaItemDTO])
    case transcodeProgress(percent: Double)
    case transcodeReady(playableURL: String)
    case connectionStatus(paired: Bool, reachable: Bool)
    case error(code: String, message: String)
}

struct MediaItemDTO: Codable {
    let name: String
    let path: String
    let kind: String       // "video" | "audio" | "directory"
    let size: Int64?
    let modifiedAt: Date?
}
```

### 4.2 传输通道选择

| 场景 | 通道 | 原因 |
|---|---|---|
| 请求/响应（浏览目录、命令） | `WCSession.sendMessage` | 即时、小 payload |
| 文件传输（iPhone → watch） | `WCSession.transferFile` | 后台可投递、可靠、带 metadata |
| 实时播放代理流 | **不走 WCSession**，iPhone 开本地 HTTP server | AVPlayer 需要可 seek 的 URL 源 |
| 大文件通知 | `WCSession.transferUserInfo` 或 `WCSession.sendMessage` + `transferFile` 复合 | 先告诉 watch 有文件要传，再传 |

### 4.3 文件落地约定

```
watch Documents/
├── Inbox/              # WCSession transferFile 落地目录
│   └── <uuid>/         # transferFile 自带子目录
│       └── actual.mp4
├── Played/             # 用户确认后移动到这里
│   └── artist-name.mp4
├── Tmp/                # 临时文件（下载中/转码中）
└── History.json        # 播放历史（UserDefaults 也存一份，JSON 是备份）
```

### 4.4 播放历史数据结构

```swift
// JSON 格式（UserDefaults + 文件双写）
struct PlaybackHistoryRecord: Codable {
    let id: String           // URL.path 哈希
    let fileName: String
    let filePath: String
    var position: TimeInterval
    var duration: TimeInterval
    var lastPlayedAt: Date
}
```

### 4.5 同步冲突处理

| 冲突场景 | 处理策略 |
|---|---|
| watch 离线时 iPhone 推送文件 | `transferFile` 自动排队，watch 重连后继续投递 |
| iPhone 端文件被删除但 watch 历史仍有记录 | 打开时检测文件是否存在，不存在则清除历史条目 |
| 两端同时播放同一文件 | 各自独立，不冲突（watch 不回传状态给 iPhone） |
| WCSession 连接断开重连 | `sessionReachabilityDidChange` → 重建传输队列 |

---

## 5. UI/UX 设计规范

### 5.1 watchOS 平台约束

| 约束 | 值 | 影响 |
|---|---|---|
| 屏幕尺寸 | 410 × 502 pt (Apple Watch Ultra 2, 49mm) | 最大；紧凑模式 384 × 464 pt |
| 可用控件 | List / ScrollView / Button / NavigationLink / Slider | 不支持某些 iOS 控件（Picker 受限） |
| 交互方式 | Digital Crown / 触摸 | 无手势拖拽（亮度/音量手势不可能） |
| 文本显示 | 单行 ~30 字符 | 文件名需截断或缩略 |
| 播放控制 | SystemPlaybackView | AVPlayer 自动提供锁屏控制 |

### 5.2 导航结构

```
WatchRootView
├── Tab 1: 最近播放（WatchHomeView）
│   └── WatchPlayerView（fullScreenCover）
├── Tab 2: 文件浏览（WatchLocalBrowserView）
│   └── WatchPlayerView（push）
└── Tab 3: 设置（WatchSettingsView）
    ├── WatchHistoryView
    └── WatchSyncStatusView
```

### 5.3 关键页面设计

#### WatchPlayerView（播放页）

```
┌──────────────────────┐
│  ⏸  00:42 ─────● 02:15 │  ← 控制条（AVPlayerLayer + 叠加控制）
│                        │
│       AVPlayerLayer    │  ← 全屏视频渲染
│                        │
│   [  ] ← Digital Crown │  ← 旋转精确定位 seek
└──────────────────────┘
```

- **AVPlayerLayer** 全屏铺满，黑底
- **控制条** 覆盖在视频上，透明玻璃效果，上滑呼出/下滑隐藏
- **Digital Crown** 旋转 → 进度条精确 seek（±0.5s/click），长按 ±10s
- **双击屏幕** → 播放/暂停
- **左右边缘轻扫** → 快进/快退 15s
- **上滑** → 呼出控制条（进度条 + 倍速 + 轨道选择）

#### WatchLocalBrowserView（文件浏览）

```
┌──────────────────┐
│  📁 文件          │  ← NavigationBar 标题
│  Documents/       │
│  ├ video1.mp4    │  ← 列表项：图标 + 文件名 + 大小
│  ├ movie.mkv     │  ← mkv 显示 ⚠️ 图标（需代理转码）
│  ├ album.mp3     │
│  └ 📁 folder/    │  ← 子目录
└──────────────────┘
```

- 文件类型图标：视频🎬、音频🎵、目录📁
- 非原生格式（mkv/avi 等）标注⚠️，点击提示"需 iPhone 代理"
- 空状态：引导用户用 iPhone 伴侣 App 或 WCSession 传输文件

#### WatchHomeView（最近播放）

```
┌──────────────────┐
│  最近播放          │
│  ▸ video1.mp4 02:15│  ← 卡片：图标 + 文件名 + 进度 + 最近时间
│  ▸ movie.mkv 1:45:│
│                   │
│  🔗 iPhone 连接    │  ← 连接状态指示器
└──────────────────┘
```

### 5.4 视觉规范

| 项 | 值 |
|---|---|
| 背景色 | `.black`（视频播放不透明，其他页深色） |
| 强调色 | 与 iOS AccentColor 一致（橙色 `#FF8A00`） |
| 字体 | SF Pro，动态类型（`Font(.caption1, .caption2, .body)`） |
| 列表行高 | ~48pt（标准 watch List） |
| 图标 | SF Symbols，尺寸 `.font(.title3)` |
| OSD | 半透明黑色胶囊 + SF Symbol 图标 + 文字，2s 自动消失 |
| 控制条 | `.ultraThinMaterial` 半透明玻璃 |

### 5.5 系统控件利用

watchOS 提供 `SystemPlaybackView` —— 一个系统样式的播放控制覆盖层。但 AVPlayer 配置 `AVPlayerViewController` 在 watchOS 不可用，需自建 UI。**`AVPlayer` + `AVPlayerLayer` + 自建控制条** 是唯一可行路径。

---

## 6. 性能优化方案

### 6.1 内存管理

| 问题 | 策略 |
|---|---|
| AVPlayerLayer 视频缓冲过大 | 设置 `automaticallyWaitsToMinimizeStalling = true` + `preferredForwardBufferDuration` 小值（2s） |
| 同时存在多个 AVPlayer 实例 | 全局单例 WatchPlayerCore，切换文件时先 `player.pause()` 再 `player = AVPlayer(url:)` |
| 历史记录列表一次性加载 | 限制显示最近 50 条，按需分页 |
| 图片（如果有） | 不加载任何缩略图（watch 性能不允许） |

### 6.2 电池优化

| 问题 | 策略 |
|---|---|
| 后台音频耗电 | 无视频轨播放 + `AVPlayer` 自动优化 |
| AVPlayerLayer CPU 占用 | watch 屏幕关闭后自动暂停播放（`.onDisappear` + scenePhase） |
| Digital Crown 事件 | 使用 `digitalCrownRotation` 带阈值过滤，避免每度都触发 seek |

### 6.3 启动速度

| 阶段 | 优化 |
|---|---|
| WCSession 激活 | `application(_:didFinishLaunchingWithOptions:)` 立即 activate，不阻塞 UI |
| 历史记录加载 | 异步 Task 加载 JSON，Skeleton UI 先显示 |
| AVPlayer 初始化 | 惰性加载，进入 PlayerView 时才创建 |

### 6.4 网络效率

| 问题 | 策略 |
|---|---|
| watch → iPhone 网络请求 | HLS 走局域网 Wi-Fi，CDN 域名优先 |
| 大文件传输 | `transferFile` + 后台投递；iPhone 端分片后传输 |
| DNS 解析 | 缓存常用服务器地址 |

### 6.5 存储管理（关键约束）

**watchOS 实际可用存储**：watch App 沙盒可用空间约 **1-2GB**（取决于剩余系统空间），必须有存储管理策略。

| 策略 | 实现 |
|---|---|
| **自动清理已播放文件** | 播放完成（endFile eof）→ 可选删除原文件（设置项：自动清理开关） |
| **最大存储配额** | 设置上限（默认 1GB，可配置 500MB / 1GB / 2GB），超配额时按 LRU 清理最久未播放的文件 |
| **存储状态 UI** | 设置页显示当前占用 / 配额，进度条可视化；超过 80% 时弹出警告 |
| **清理缓存** | 所有临时文件（Tmp/）和 thumbnail 缓存可一键清空 |
| **大文件警告** | 接收超过 500MB 的文件时弹窗确认 |
| **HLS 流式播放不落地** | iPhone 代理 HLS 流不走文件落地，AVPlayer 直接 URL 播放，零空间占用 |
| **已播标记** | History.json 中 `cleanupFile` 布尔，播放完成后标记 → 下次清理 |

```swift
// 存储管理核心逻辑
class WatchStorageManager {
    let quota: UInt64  // 默认 1GB
    let lowWatermark: Double = 0.8  // 80% 时警告
    
    func currentUsage() -> UInt64
    func needsCleanup() -> Bool { currentUsage() >= quota }
    func cleanup() async  // 按 LRU 删文件
}
```

### 6.6 iOS target 改造风险缓解

当前 iOS target 是 `watchapp2-container` 类型（productType = `com.apple.product-type.application.watchapp2-container`），**不能有源码**，且有隐式 stub binary 机制。

| 场景 | 策略 |
|---|---|
| **Phase 1-3（无 iPhone 伴侣源码）** | **保持 watchapp2-container 不变**。所有逻辑放在 watch target，iPhone 仅作为 watch App 的容器嵌入 |
| **Phase 4+（需要 iPhone 伴侣源码）** | **新建 companion iOS target**（`com.apple.product-type.application`），而不是改现有 watchapp2-container。现有 target 重命名为 `VistaPlayer Container`，新建 `VistaPlayer Companion` target |
| **具体操作** | 1) Copy 现有 iOS target → 改名为 Companion，productType 改为 application；2) 添加 Sources phase；3) 保留原 watchapp2-container target 仅做嵌入 |
| **风险** | 历史验证过改 productType 为 application 会导致 CopyAndPreserveArchs vs Sources phase 冲突。通过**新建 target 而非修改**避免 |

---

## 7. 测试策略

### 7.1 分层测试

| 层 | 测试类型 | 工具 | 覆盖目标 |
|---|---|---|---|
| WatchPlayerCore | 单元测试 | XCTest | 状态机转换、pause/resume/seek、倍速、异常处理（无文件/无效 URL） |
| WatchPlaybackInfo | 单元测试 | XCTest | @Published 正确发布、position 定时更新 |
| WatchConnectivityManager | 集成测试 | XCTest | session activate、消息收发、文件落地 |
| WatchFileTransfer | 集成测试 | XCTest + WCSession | transferFile 接收、进度回调、文件名 metadata 传递 |
| WatchPlayerView | UI 测试 | XCUITest | 点击播放按钮、进度条拖动、Crown seek |
| WatchLocalBrowserView | UI 测试 | XCUITest | 文件列表显示、点击进入子目录 |
| ProxyStreamService（iPhone） | 集成测试 | XCTest | HTTP 请求路由、文件流、错误处理 |

### 7.2 测试设备矩阵

| 设备 | 用途 |
|---|---|
| Apple Watch Ultra 2 (49mm) 真机 | 主力开发设备，验证最大屏幕布局 |
| Apple Watch Series 10 (46mm) 真机 | 验证紧凑模式布局 |
| watchOS Simulator | 快速迭代、自动测试 |
| iPhone 15/16 真机 | 测试 WCSession 配对、代理服务 |

### 7.3 关键测试场景

1. **文件接收链路**：iPhone 发送 → WCSession → watch 落地 → BrowserView 刷新
2. **播放状态恢复**：播放 2min → 退出 App → 重启 → 打开历史 → 从 2min 继续
3. **断网重连**：播放中关闭蓝牙/离开 Wi-Fi → 恢复连接 → 继续播放
4. **低电量模式**：进入低电量模式 → 自动降低缓冲 → 退出低电量恢复
5. **后台音频**：锁屏后继续播放 10min → 系统不终止、音频连续
6. **格式兼容性**：AVPlayer 原生支持的 5 种格式全过 + FLAC fallback 路径
7. **并发控制**：Digital Crown 旋转同时点按屏幕 → 无状态错乱

### 7.4 测试脚本示例（手动验证清单）

```
手动测试清单：
[ ] iPhone → watch 文件传输（mp4 / mp3 / flac / mkv 尝试代理）
[ ] watch 本地文件浏览 + 子目录下钻
[ ] 播放：play/pause/seek/倍速(1.0→2.0)
[ ] 断点续播（退出 App → 重开）
[ ] 后台音频 5min（锁屏/熄屏）
[ ] 控制中心 NowPlaying：显示标题 + 基本控制
[ ] Digital Crown 精确 seek
[ ] 历史记录：打开 → 进度 5s 落盘 → 重开
[ ] iPhone 代理 SMB 服务器（添加 → 浏览 → 播放 mkv）
[ ] 代理转码进度显示
[ ] WCSession 断连 → 重连 → 自动恢复
[ ] 内存压力测试：连续播放 5 个文件 → 无泄漏
[ ] 电池消耗：1h 播放 ≤ 20%
```

---

## 8. 安全合规措施

### 8.1 隐私清单（PrivacyInfo.xcprivacy）

watchOS App Store 上架必须包含 `PrivacyInfo.xcprivacy`，声明以下 API：

| 数据 | API | 必需理由 |
|---|---|---|
| 文件时间戳 | `fileModificationDate` | 历史记录排序 |
| 文件内容 | FileManager 读取 | 媒体播放 |
| 网络连接 | URLSession | HLS/http 播放、iPhone 代理通信 |
| 设备位置（可选） | CLLocationManager | 如果需要 WiFi 代理 IP 自动发现 |

### 8.2 Entitlements

| Entitlement | 用途 | 必要性 |
|---|---|---|
| `com.apple.developer.networking.wifi-info` | 获取 iPhone 本地 HTTP server 的 IP | 如果走 Bonjour 自动发现则需要 |
| `com.apple.developer.networking.networkextension` | — | 不需要（不做 VPN/代理） |
| iCloud / App Group | — | 不需要（WCSession 已处理文件传输） |

**简化：watch App 不需要 iCloud 或 App Group entitlement，因为 WatchConnectivity 是 Apple 官方的 iPhone↔watch 通道。**

### 8.3 App Transport Security

```xml
<key>NSAppTransportSecurity</key>
<dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
    <!-- iPhone 代理走 http://<local-ip>:xxxx 局域网 -->
    <key>NSAllowsArbitraryLoads</key>
    <false/>
</dict>
```

### 8.4 审核风险规避

| 风险 | 规避 |
|---|---|
| 从互联网下载内容 | 不内置任何版权内容；明确标注"支持用户自有媒体播放" |
| SMB/WebDAV 服务器 | 仅连接用户自己配置的服务器；不提供公共服务器列表 |
| 转码功能 | 使用 AVFoundation 系统 API（AVAssetExportSession）；ffmpeg 作为可选 fallback 放在 iPhone 伴侣 App 中（需要单独评估） |
| WCSession 传输 | Apple 官方 API，合规 |

### 8.5 LGPL 合规（如引入 ffmpeg 做转码）

如果 iPhone 伴侣 App 要引入 ffmpeg 做转码 fallback，需遵守：
1. **不添加 GPL 组件**（--disable-gpl，剔除 x264/x265/xvid）
2. **动态库链接**（满足 LGPL v2.1 §6 可替换要求）
3. **许可证声明页** + **源码获取方式**

**建议**：AVAssetExportSession 优先（Apple 原生 API，无许可证风险）；ffmpeg 仅在 AVAssetExportSession 转码失败时作为 fallback。

---

## 9. App Store 上架准备工作

### 9.1 构建配置

| 项 | 值 | 说明 |
|---|---|---|
| iOS target Bundle ID | `com.nuanyue.watchOS.VistaPlayer` | 当前 |
| watch target Bundle ID | `com.nuanyue.watchOS.VistaPlayer.watchkitapp` | 当前 |
| watch deployment target | **改为 watchOS 10**（不能是 26.5 未来版本！） | 关键：26.5 无法上架 |
| iOS target type | `application`（当前 watchapp2-container 需改为 application） | 如果 iPhone 伴侣 App 需要源码 |
| WKWatchOnly | YES | watch App 独立运行 |

### 9.2 Xcode 项目配置变更清单

1. **watch deployment target**：`WATCHOS_DEPLOYMENT_TARGET = 10.0`（必须改为可上架的版本号）
2. **iOS target productType**：如果需要 iPhone 伴侣 App 源码，从 `watchapp2-container` 改为 `application`
3. **iPhone deployment target**：iOS 17+（当前配置确认）
4. **Info.plist（iOS）**：
   - 添加 WiFi 代理需要的 `NSLocalNetworkUsageDescription`（"用于发现局域网内的 VistaPlayer Watch 代理服务"）
   - 如果有文件选择：`UIFileSharingEnabled = YES` + `LSSupportsOpeningDocumentsInPlace = YES`
5. **Info.plist（watch）**：
   - 添加后台音频：`UIBackgroundModes = ["audio"]`
6. **Capabilities**：
   - watch：Background Modes → Audio
   - iOS（伴侣）：如果有 WiFi 上传，需要 Local Network capability

### 9.3 App Store Connect 准备

| 项 | 内容 |
|---|---|
| App 名称 | VistaPlayer for Watch |
| 副标题 | Apple Watch 本地视频播放器 |
| 关键词 | watchOS, video player, local playback, Apple Watch |
| 隐私政策 URL | 需要一个（之前 marketing/site/privacy.html 可以复用或更新） |
| App 截图 | watchOS 屏幕尺寸 410×502 / 384×464（Ultra 2 + Series 10 各一套） |
| App 描述 | 强调文件管理 + 本地播放工具属性；不提到版权内容 |
| 年龄分级 | 4+（无暴力/色情内容） |

### 9.4 审核前检查清单

- [ ] watchOS deployment target 是 **正式版本号**（不是未来版本）
- [ ] iPhone deployment target 是正式版本
- [ ] `PrivacyInfo.xcprivacy` 包含所有必需 API 声明
- [ ] Info.plist 的 `NSLocalNetworkUsageDescription` 等字符串合理
- [ ] Entitlements 不包含未授权的 capability
- [ ] 二进制文件已剥离调试符号（`strip -S`）
- [ ] iPhone 伴侣 App 不调用任何被 App Store 禁止的私有 API
- [ ] 无硬编码的版权内容/演示链接
- [ ] TestFlight 完整内测通过（至少 5 名测试者覆盖 iPhone + watch 配对）
- [ ] 崩溃日志无高频 crash（WatchCrashCount 较低）

### 9.5 TestFlight 内测计划

| 阶段 | 范围 | 目标 |
|---|---|---|
| Internal Testing | 开发者账号内部成员（1-10 人） | 功能走通、无 crash |
| External Testing（Beta） | 开放注册（100-200 人） | 格式兼容性、代理稳定性、电量 |
| External Testing（GM） | 精选用户（50 人） | 确认上架质量 |

---

## 10. 里程碑与时间估算

| 里程碑 | 内容 | 交付标准 | 估算 |
|---|---|---|---|
| M0 架构搭建 | 建目录结构、删除模板代码、创建 WatchPlayerCore stub、配置 SPM/文件 | Xcode 编译通过、空壳可运行 | 0.5 天 |
| M1 播放核心 | WatchPlayerCore + WatchPlaybackInfo + WatchPlayerView（AVPlayer 播本地文件） | watch 真机播 mp4：play/pause/seek/倍速 | 2-3 天 |
| M2 文件传输 | WatchConnectivityManager + WatchFileTransfer + WatchLocalBrowserView | iPhone → watch 传文件 → watch 浏览 → 播放 | 2-3 天 |
| M3 历史与设置 | WatchHistoryView + WatchAppSettings + WatchSettingsView | 断点续播、历史列表、偏好持久化 | 1-2 天 |
| M4 系统集成 | WatchNowPlayingController + WatchAudioSessionManager | 锁屏控制、后台音频、中断恢复 | 1-2 天 |
| M5 iPhone 代理 | ProxyStreamService + TranscodeEngine + PhoneConnectivityManager | SMB/WebDAV 浏览 + 转码播放 + HLS 直链 | 5-7 天 |
| M6 体验打磨 | Digital Crown 交互、控件动画、空状态、错误提示 | 真机走查 90% 体验项通过 | 2-3 天 |
| M7 合规与上架 | PrivacyInfo + entitlements + deployment target 修正 + TestFlight + 审核材料 | TestFlight GM → App Store 提审 | 2-3 天 |

**总计**：~14-21 个工作日（按里程碑串行；M5 是最大块）

---

## 11. 风险与应对

| 风险 | 等级 | 概率 | 应对 |
|---|---|---|---|
| watchOS deployment target 改成 10 后某些 API 不可用 | 中 | 低 | 提前跑通编译；AVPlayer + MPRemoteCommandCenter 在 watchOS 10 完全可用 |
| AVPlayer 对某些格式的字幕支持不足 | 中 | 中 | 优先测原生格式；ASS 字幕走 iPhone 代理硬烧 |
| WCSession 文件传输大文件不稳定 | 高 | 中 | `transferFile` + metadata；分片小文件传输；代理转码到 HLS 减少大文件 |
| ProxyStreamService 在后台被系统杀掉 | 高 | 中 | iPhone 代理需要 keep-alive；关键路径考虑 iPhone 前台常驻 |
| AVAssetExportSession 转码太慢 | 中 | 高 | 仅代理非原生格式；常用格式尽量保留 AVPlayer 直接播放 |
| 上架审核 4.x | 低 | 中 | 无内置内容、强调文件管理 + 播放工具属性；审核前预演风险场景 |
| 屏幕适配（384-502pt） | 低 | 中 | SwiftUI GeometryReader 自适应；真机测两种尺寸 |

---

## 附录 C：Lite 替代方案（仅 watch，无 iPhone 代理）

> 如果你觉得上面的双层架构（iPhone 代理 + watch 原生）仍然太复杂，这里有一个极简方案。

### C.1 核心思路

**去掉 iPhone 伴侣 App，watch 独立运行**。WiFiUploadServer 直接在 watch 上开 HTTP 服务，用户用电脑或手机浏览器直接传文件到 watch。

### C.2 架构

```
┌─ Watch App ──────────────────────────────────────────────┐
│  WatchPlayerCore（AVPlayer）                                │
│  WatchLocalBrowserView（沙盒文件浏览）                       │
│  WatchHistoryView（历史记录）                                │
│  WatchSettingsView（设置 + 存储管理）                        │
│  WiFiUploadServer（直接跑在 watch，端口 8080，4 位安全码）     │
│  WatchStorageManager（1GB 配额 + LRU 清理）                  │
│  WatchNowPlayingController（锁屏控制）                       │
└───────────────────────────────────────────────────────────┘
```

### C.3 功能范围

| 功能 | 支持 |
|---|---|
| 本地播放（mp4/m4v/mov/mp3/m4a/wav/aac） | ✅ AVPlayer 原生 |
| 断点续播 | ✅ |
| 倍速播放 | ✅ |
| 进度条 + Digital Crown seek | ✅ |
| 锁屏/控制中心 | ✅ |
| 后台音频 | ✅ |
| WiFi 上传（浏览器→watch） | ✅ WiFiUploadServer 直接复用 |
| 播放历史 | ✅ |
| 存储管理 | ✅ |
| SMB/WebDAV | ❌ 无代理 |
| mkv/avi/flv 等非原生格式 | ❌ AVPlayer 不支持 |
| FLAC/OGG/Opus | ❌ 无代理转码 |
| PiP | ❌ watchOS 不支持 |

### C.4 工作量估算

| 里程碑 | 内容 | 估算 |
|---|---|---|
| M0 架构搭建 | 目录结构 + 编译 | 0.5 天 |
| M1 播放核心 | AVPlayer + PlayerView | 2-3 天 |
| M2 文件管理 | WiFiUploadServer 复用 + LocalBrowser + 存储管理 | 1-2 天 |
| M3 历史与设置 | History + Settings + 断点续播 | 1-2 天 |
| M4 系统集成 | NowPlaying + 后台音频 + 中断 | 1 天 |
| M5 上架 | PrivacyInfo + 审核 | 1-2 天 |

**总计：~6-10 个工作日**（比完整方案快 50%+）

### C.5 关键代码改动

WiFiUploadServer 在 watch 上跑有一个**需要修改的点**：`NWListener` 在 watchOS 上能否接受入站 TCP 连接？

> ⚠️ **风险确认**：历史经验（前次 iCloud 导入方案研究）表明 **watchOS 限制入站 TCP 连接**。WiFiUploadServer 用 `NWListener` 监听端口，这在 watchOS 上可能不可行。

**替代方案**：
- **iPhone 代理转发**：iPhone 跑 WiFiUploadServer（接受 HTTP 上传）→ iPhone 用 WCSession `transferFile` 推送到 watch
- 这样就回到了**双层架构 Phase 2 的最简版**

### C.6 决策点

| 选项 | 内容 | 推荐 |
|---|---|---|
| **A：完整方案** | iPhone 代理 + SMB/WebDAV/转码 + watch 原生播放 | 功能最全，但最复杂 |
| **B：Lite + WiFiUpload 在 iPhone** | iPhone 仅做上传入口，不做代理浏览/转码；watch 只放 AVPlayer 原生格式 | **推荐** — 复杂度适中，覆盖核心播放体验 |
| **C：纯 Lite** | 一切在 watch 上，WiFiUploadServer 在 watch 跑 | 最简单但 WiFi 上传可能不可行 |

**建议选 B**：iPhone 跑 WiFiUploadServer（已写好）+ WCSession 文件传输到 watch + watch AVPlayer 播放。不做 SMB/WebDAV 代理、不做转码、不做格式代理。只支持 AVPlayer 原生格式（mp4/m4v/mov/mp3/m4a/wav/aac）。

---

## 12. 执行步骤（本计划获批后）

**根据你选择的方案层级执行：**

### 完整方案（双层）执行步骤：

1. **M0**：清理 watch 模板代码 → 建目录结构 → 配置 watch deployment target → 创建 AppDelegate stub → 编译通过
2. **M1**：编写 WatchPlayerCore（AVPlayer 封装）→ WatchPlaybackInfo（@Published）→ WatchEventBus → WatchPlayerView（AVPlayerLayer + 控制条）→ 真机播本地 mp4
3. **M2**：编写 WatchConnectivityManager（WCSession）→ WatchFileTransfer（transferFile 接收落地）→ WatchLocalBrowserView → iPhone 端发送测试 → watch 接收播放
4. **M3**：实现 JSON/JSONEncoder 历史持久化 → WatchHistoryView → WatchAppSettings + WatchSettingsView → 断点续播
5. **M4**：MPRemoteCommandCenter 集成 → AVAudioSession.playback 配置 → 中断/路由处理 → 锁屏控制
6. **M5**：WiFiUploadServer 复用到 iPhone target → 创建 ProxyStreamService（HTTP server）→ PhoneConnectivityManager（iPhone 端 WCSession delegate）→ 实现 browseSMB/browseWebDAV/transcode 命令 → watch 端 RemoteBrowserView（如需要）
7. **M6**：Digital Crown 精确定位 seek → 控件动画优化 → 空状态/错误提示 → 真机体验走查
8. **M7**：修正 deployment target 到 watchOS 10 → 添加 PrivacyInfo.xcprivacy → 配置 entitlements → TestFlight 内部测试 → 修复 crash → 准备审核材料 → 提审

---

## 附录 A：iOS vs watchOS PlayerCore API 映射

```swift
// iOS PlayerCore（参考接口）                watch WatchPlayerCore（AVPlayer 实现）
// ─────────────────────────────────────   ──────────────────────────────────────────
func open(urls:startIndex:)                func open(url: URL)
func togglePause()                         func togglePause()
func seek(to: TimeInterval)                func seek(to: TimeInterval)
func seek(by: TimeInterval)                func seek(by: TimeInterval)
func setSpeed(_: Double)                   func setSpeed(_: Double)
func selectAudioTrack(id: Int?)            // AVPlayer.trackAssociations 或 legible
func selectSubtitle(id: Int?)              // 同上
var canPlayNext: Bool                      // 可扩展支持播放列表
var canPlayPrevious: Bool                  // 同上
let info: PlaybackInfo                     let info: WatchPlaybackInfo
let eventBus: EventBus                     let eventBus: WatchEventBus
```

## 附录 B：参考工程关键文件路径

| 参考内容 | 路径 |
|---|---|
| iOS PlayerKit（PlayerCore 设计参考） | `code/VistaPlayer/Packages/PlayerKit/Sources/PlayerKit/` |
| iOS MPVCore（MPV 引擎，不直接用） | `code/VistaPlayer/Packages/MPVCore/Sources/MPVCore/` |
| WiFiUploadServer（可复用） | `code/VistaPlayer/VistaPlayer/SystemIntegration/WiFiUploadServer.swift` |
| UploadSession（可复用） | `code/VistaPlayer/VistaPlayer/SystemIntegration/WiFiUploadSession.swift` |
| AudioSessionManager（可复用+修改） | `code/VistaPlayer/VistaPlayer/SystemIntegration/AudioSessionManager.swift` |
| NowPlayingController（参考模式） | `code/VistaPlayer/VistaPlayer/SystemIntegration/NowPlayingController.swift` |
| RemoteServer / SMBStreamAdapter（iPhone 代理用） | `code/VistaPlayer/VistaPlayer/Models/RemoteServer.swift` + `SystemIntegration/SMBStreamAdapter.swift` |
| iOS TECHNICAL_DESIGN.md | `code/VistaPlayer/docs/TECHNICAL_DESIGN.md` |
| libmpv 交叉编译脚本 | `code/VistaPlayer/Vendor/scripts/build-mpv-ios.sh` |
| watch 当前模板 | `VistaPlayer Watch App/ContentView.swift` + `VistaPlayerApp.swift` |
