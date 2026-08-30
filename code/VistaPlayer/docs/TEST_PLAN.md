# VistaPlayer for iOS — 技术测试方案

> 版本：v1.0（基线：当前代码 + `docs/TECHNICAL_DESIGN.md`，用例均已对照源码核对）
> 读者：测试工程师。本文档中的每条用例均可直接执行或转化为自动化脚本。
> 用例总数：**248 条**（功能 149 / UI 54 / 端到端 13 / 异常边界 16 / 非功能 16）。

---

## 1. 概述

### 1.1 测试目标

1. 验证 VistaPlayer（iOS 17+，SwiftUI + libmpv 内核）全部已交付功能符合 `docs/TECHNICAL_DESIGN.md` 的设计与源码实现的业务规则。
2. 保障核心链路质量：本地/SMB/WebDAV 播放、断点续播、手势体系、后台音频/PiP/锁屏控制、Wi-Fi 上传。
3. 暴露非功能风险：mpv 实例生命周期泄漏、stream_cb 线程问题、长时间播放稳定性、起播性能。
4. 为回归测试提供可复用、可追踪（用例 ID）的用例库，并标注自动化覆盖建议。

### 1.2 测试范围

| 层次 | 模块 | 说明 |
|---|---|---|
| PlayerKit（纯逻辑） | PlayerCore 状态机、播放列表/连播、LoopMode、TrackSelector 语言级联、SubtitleMatcher、AppSettings、ThumbnailCache、EventBus | 已有 XCTest，重点回归 + 补充边界 |
| MPVCore（桥接/渲染） | MPVController 五步初始化管线、MPVPlaybackEngine（hwdec 回退链）、GLESVideoRenderer、ThumbnailExtractor、MPVStreamBridge（stream_cb） | 集成测试为主，需真机/模拟器 + MPVBridge |
| MediaSources | LocalSource（security-scoped bookmark）、SMBSource（vpsmb:// + SMBReadStream）、WebDAVSource（自研 PROPFIND） | 单测 + 真实服务器集成 |
| DesignSystem | OSDManager/OSDToast、GlassPanel、DSPanel、DSColor | 随 UI 测试覆盖 |
| App 层（VistaPlayer/） | AppModel 装配/断点续播/后台切换、全部 Views、SystemIntegration（AudioSessionManager、NowPlayingController、OrientationController、PiPController、WiFiUpload、KeychainHelper、RuntimeLocalization、RemoteServerStore、HistoryStore） | **当前无测试 target**，以手动 + XCUITest 为主 |

明确不在本期范围：Vendor 交叉编译管线本身（构建脚本属于 CI 验证项）、App Store 提审材料合规审查（许可证页内容在 UI 用例中只做存在性检查）。

### 1.3 测试环境

| 项 | 配置 |
|---|---|
| Xcode | 15 以上（工程以 iOS 17 为部署目标，建议同时在最新稳定版 Xcode 验证） |
| 模拟器 | iPhone 15（iOS 17.x）、iPhone 16 Pro（最新 iOS）、iPad Air 13"（iPad 适配验证） |
| 真机（必做） | 至少 1 台 iPhone（验证硬解/后台音频/PiP/中断/方向旋转——这些在模拟器上不可信）+ 1 台 iPad |
| 构建 | Debug 用于日常；Release 用于性能/稳定性基线 |
| SMB 测试服务器 | 任选其一：macOS「系统设置 → 共享 → 文件共享」开启 SMB；或 Samba 4（Docker `dperson/samba`）。需准备：匿名共享、带账号密码的共享、含中文/空格文件名的目录、空目录、>4GB 大文件、1080p/4K H.264 与 HEVC 样本、含多音轨多字幕的 mkv、损坏文件 |
| WebDAV 测试服务器 | Docker `bytemark/webdav` 或 macOS `wsgidav`；需准备：Basic Auth 开启/关闭两种、http 与 https（自签证书，预期失败路径）、错误凭证场景 |
| HTTP 流 | 局域网静态 HTTP 服务（`python3 -m http.server`）托管 mp4/HLS(m3u8+ts) 样本 |
| 网络工具 | Network Link Conditioner（模拟弱网/断网）、Charles/Wireshark（可选，抓 WebDAV/SMB 包排查） |
| 浏览器 | macOS Safari/Chrome（Wi-Fi 上传页面对端） |

### 1.4 测试类型划分

| 类型 | 范围 | 工具 | 执行时机 |
|---|---|---|---|
| 单元测试 | PlayerKit 全部、MediaSources 解析层、DesignSystem OSDManager、WiFiUploadServer 端口/安全码逻辑 | XCTest（`swift test` / Xcode） | 每次提交 |
| 集成测试 | MPVCore（真实 libmpv：生命周期/渲染/抽帧/引擎事件）、SMB/WebDAV 真实服务器 | XCTest + 测试服务器 | 每日 / 合并前 |
| UI 测试 | 各视图布局与交互、手势、适配 | XCUITest（部分）+ 手动走查 | 每迭代 |
| 端到端 | 跨模块完整用户流程 | 手动为主 | 每版本发布前 |
| 非功能 | 内存/泄漏、性能、稳定性 | Instruments（Leaks/Allocations/Time Profiler）、XCTest Metric、手动 | 每版本发布前 |

---

## 2. 功能测试用例

### 2.1 PlayerCore 状态机与播放控制（FUNC-CORE）

> 依据：`PlayerState.allowedTransitions`（idle→loading→playing⇄paused→stopping→idle）、`PlayerCore.swift`。可用 MockEngine 全量自动化。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-CORE-001 | P0 | MockEngine 注入 PlayerCore | `open(url)` | 状态 idle→loading；`engine.loadFile` 被调用；playlist 含 1 项、currentIndex=0 |
| FUNC-CORE-002 | P0 | loading 状态 | 引擎回调 `fileLoaded` | 状态 →playing；EventBus 收到 `.fileLoaded` |
| FUNC-CORE-003 | P0 | playing 状态 | `togglePause()` | 状态 →paused；engine.pause 被调用 |
| FUNC-CORE-004 | P0 | paused 状态 | `togglePause()` | 状态 →playing；engine.play 被调用 |
| FUNC-CORE-005 | P1 | playing 状态 | 引擎侧上报 `pauseChanged(true)`（如锁屏暂停） | 状态自动同步为 paused（不经 togglePause） |
| FUNC-CORE-006 | P0 | 任意非 idle 状态 | `stop()` | 经 stopping 回 idle；playlist 清空；position/duration 归零 |
| FUNC-CORE-007 | P1 | idle 且 playlist 非空（自然播完后） | `togglePause()` | 从当前项头重新播放（重播语义） |
| FUNC-CORE-008 | P1 | — | 直接调用 `transition(to:)` 做非法转换（如 idle→playing） | 抛 `PlayerCoreError.illegalTransition`，状态不变 |
| FUNC-CORE-009 | P1 | engine 为 nil | `open(url)` | 抛 `PlayerCoreError.engineUnavailable`，不崩溃 |
| FUNC-CORE-010 | P1 | playlist 3 项 | `open(urls, startIndex: 5)` | 抛 `playlistIndexOutOfRange`，状态不变 |
| FUNC-CORE-011 | P0 | playlist 3 项、currentIndex=0 | `playNext()` | 加载第 2 项；`canPlayPrevious=true` |
| FUNC-CORE-012 | P1 | currentIndex 为最后一项 | `playNext()` / 检查 `canPlayNext` | 无操作；`canPlayNext=false`（UI 上下一集按钮应禁用） |
| FUNC-CORE-013 | P0 | playing，position=100 | `seek(to: 50)` | engine.seek(50) 被调用；info.position=50 |
| FUNC-CORE-014 | P1 | position=5 | `seek(by: -10)` | info.position 被钳制为 0（不为负） |
| FUNC-CORE-015 | P0 | playing | `setSpeed(0.1)` / `setSpeed(8.0)` | 分别被钳制到 0.25 / 4.0 |
| FUNC-CORE-016 | P1 | playing | `setVolume(-5)` / `setVolume(150)`；`setVideoZoom(0.5)` / `(10)` | 音量钳制 0/100；缩放钳制 1.0/4.0 |
| FUNC-CORE-017 | P1 | 播放中手动选过轨 | `playItem(at:)` 换文件 | 用户选轨标记复位，新文件重新启用语言级联 |
| FUNC-CORE-018 | P1 | engine loadFile 会失败 | `open` 一个失败 URL | 状态回到 idle，错误上抛，不停留在 loading |
| FUNC-CORE-019 | P1 | 播放中 | 引擎上报 `mediaTitleChanged("")` | 空标题不覆盖已有标题 |

### 2.2 连播与循环模式（FUNC-LOOP）

> 依据：`LoopMode.indexAfterEOF` 与 `PlayerCore.handleEndFile`。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-LOOP-001 | P0 | 3 项列表，loopMode=.off，current=0 | 模拟 EOF | 连播第 2 项 |
| FUNC-LOOP-002 | P0 | 3 项列表，loopMode=.off，current=2（末项） | 模拟 EOF | 不连播，状态回收至 idle |
| FUNC-LOOP-003 | P0 | loopMode=.single | 模拟 EOF | 重播当前项（index 不变） |
| FUNC-LOOP-004 | P0 | 3 项列表，loopMode=.list，current=2 | 模拟 EOF | 回到第 1 项（取模回绕） |
| FUNC-LOOP-005 | P0 | 3 项列表，loopMode=.shuffle | 模拟 EOF（注入 random） | 下一项 ≠ 当前项（偏移取模保证不重复） |
| FUNC-LOOP-006 | P1 | 仅 1 项，loopMode=.shuffle | 模拟 EOF | 不连播（count≤1 时 shuffle 停止）；current 越界/count=0 时 `indexAfterEOF` 返回 nil 不崩溃 |
| FUNC-LOOP-007 | P1 | 播放中 | 模拟 endFile(reason=.error / .stop / .quit / .redirect) | 均不连播，状态回收 idle，EventBus 携带对应 reason |

### 2.3 轨道系统与语言级联（FUNC-TRACK）

> 依据：`TrackSelector`（精确 → 两字母前缀模糊 → 容器默认 → 首轨）、`PlayerCore.applyTrackCascade`。默认偏好：音轨 ["zh","en","ja"]，字幕 ["zh","chs","en"]。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-TRACK-001 | P0 | 音轨 lang: en/ja/zh | `TrackSelector.select`（偏好 zh,en,ja） | 选中 zh 轨 |
| FUNC-TRACK-002 | P0 | 音轨 lang: jpn/eng（无精确 zh） | select | 偏好 "en" 模糊命中 "eng"（前两字母前缀） |
| FUNC-TRACK-003 | P0 | 偏好 "zh"，轨道 lang 为 "zho"/"zh-Hans" | select | 模糊匹配命中 |
| FUNC-TRACK-004 | P1 | 无任何偏好语言命中，存在 isDefault 轨 | select | 选中容器默认轨 |
| FUNC-TRACK-005 | P1 | 无命中且无默认轨 / tracks 为空 | select | 前者选中首轨；后者返回 nil |
| FUNC-TRACK-006 | P0 | 播放含多音轨 mkv（未手动选过轨） | 等 trackListChanged | 自动按偏好级联选中音轨与字幕轨，info.selectedAudioID/SubtitleID 同步 |
| FUNC-TRACK-007 | P0 | 播放中用户手动选过音轨 | 同文件内再次收到 trackListChanged | 不再自动级联覆盖用户选择（userPicked 优先） |
| FUNC-TRACK-008 | P1 | 播放页音轨菜单 | 选另一条音轨 | engine 收到 aid 切换；声音随之切换（真机听感确认） |
| FUNC-TRACK-009 | P0 | 字幕菜单 | 选「关闭」 | sid 置 "no"，字幕消失，selectedSubtitleID=nil |
| FUNC-TRACK-010 | P1 | 含多条字幕的文件 | `selectSecondarySubtitle(id:)` | mpv secondary-sid 生效，双字幕同屏（主/副独立） |
| FUNC-TRACK-011 | P1 | 播放中 | `addExternalSubtitle(url)` | mpv sub-add 执行，外挂轨出现在字幕列表且带「(外挂)」标记 |
| FUNC-TRACK-012 | P1 | 播放中 | `addExternalAudio(url)` | audio-add 执行，外挂音轨可切换 |
| FUNC-TRACK-013 | P2 | 轨道无 title 无 language | 观察轨道菜单显示 | 显示「轨道 {id}」兜底文案 |

### 2.4 外挂字幕匹配（FUNC-SUB）

> 依据：`SubtitleMatcher`。全部可自动化（纯函数）。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-SUB-001 | P0 | Movie.mkv 与 Movie.ass 同目录 | `matches` | 命中 sidecar，score=1.0 |
| FUNC-SUB-002 | P0 | Movie.mkv 与 Movie.chs.ass | matches | 命中 languageTagged，score=0.9，languageTag="chs" |
| FUNC-SUB-003 | P1 | Movie.mkv 与 `Movie eng.srt`（空格分隔） | matches | 归一化后命中 languageTagged |
| FUNC-SUB-004 | P0 | Movie.mkv 与 M0vie.ass（1 字符差异） | matches | 模糊命中，strategy=.fuzzy，score=相似度×0.8（<0.9，排在规则 1/2 之后） |
| FUNC-SUB-005 | P1 | 相似度低于阈值 0.8 的字幕文件 | matches | 不返回该项 |
| FUNC-SUB-006 | P1 | 候选含 .txt/.nfo 等非字幕扩展 | matches | 被扩展名白名单（ass/ssa/srt/vtt/sub/idx/sup）过滤 |
| FUNC-SUB-007 | P1 | 多个命中（sidecar + languageTagged + fuzzy） | matches | 按 score 降序；同分按路径字典序，结果稳定 |
| FUNC-SUB-008 | P1 | 文件名含 `._-[]()+` 分隔符 | 观察 normalize | 统一归一化为空格、小写、压缩连续空白 |
| FUNC-SUB-009 | P1 | 真实环境：视频与同目录 .srt 一起播放 | mpv sub-auto=fuzzy 自动加载 | 播放后字幕自动出现（mpv 侧），且 App 层 matches 结果可用于手动选择 |

### 2.5 断点续播与播放历史（FUNC-RESUME）

> 依据：`AppModel.open`（`position > 10` 且 `position < duration - 30` 才恢复）、5s 自动落盘、EOF 清断点、`HistoryStore`。AppModel 逻辑需真机/模拟器手动或 UI 测试验证。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-RESUME-001 | P0 | 历史记录 position=120s，duration=600s | 重新打开该文件 | fileLoaded 后自动 seek 到 120s，OSD 显示「已从 02:00 继续播放」 |
| FUNC-RESUME-002 | P0 | 历史 position=5s（≤10s） | 重新打开 | 不恢复，从头播放 |
| FUNC-RESUME-003 | P0 | 历史 position=580s，duration=600s（距结尾 <30s） | 重新打开 | 不恢复，从头播放 |
| FUNC-RESUME-004 | P1 | 历史 position=570s，duration=600s（恰距结尾 30s） | 重新打开 | 恢复（边界：`position < duration - 30` 取严格小于） |
| FUNC-RESUME-005 | P1 | 历史 duration=0（时长未知） | 重新打开 | position>10 即恢复（duration==0 视为可恢复） |
| FUNC-RESUME-006 | P0 | 设置中关闭「断点续播」 | 播放至中段退出再打开 | 从头播放 |
| FUNC-RESUME-007 | P0 | 播放中 | 杀进程后重开（验证 5s 自动落盘） | 进度已持久化，重开可恢复到最近落盘点（误差 ≤5s） |
| FUNC-RESUME-008 | P0 | 一个文件自然播完（EOF） | 查看历史记录 | 断点被清除（position=0），下次从头播放 |
| FUNC-RESUME-009 | P1 | 上次播放时手动选过音轨/字幕轨 | 重新打开该文件 | fileLoaded 后恢复上次的 aid/sid 选择 |
| FUNC-RESUME-010 | P1 | WebDAV 带凭证播放（URL 内嵌 user:password） | 检查 SwiftData 中 filePath | 唯一键剔除 user:password，无明文密码落盘 |
| FUNC-RESUME-011 | P1 | 同一路径文件重复打开 | 检查历史列表 | 只有一条记录（唯一键去重），lastPlayedAt 更新 |
| FUNC-RESUME-012 | P1 | 历史中 bookmark 已 stale（文件移动后） | 从历史卡片打开 | bookmark 自动续期并成功播放；无法解析时退回裸路径（文稿目录内文件仍可播） |

### 2.6 AppSettings 与 mpv option 映射（FUNC-SET）

> 依据：`AppSettings`（UserDefaults Key 表 + `mpvInitOptions` + `parseAdvancedOptions`）。全部可自动化。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-SET-001 | P0 | 全新 UserDefaults | 首次初始化 AppSettings | 默认值：loopMode=off、resumePlayback=true、preciseSeek=true、autoRotateLandscape=true、hardwareDecoding=true、音轨偏好 [zh,en,ja]、字幕偏好 [zh,chs,en]、cacheEnabled=true、cacheSeconds=30、cacheMax=150、gestureSeekSeconds=90、longPressSpeed=2.0、invertGestureSides=false、subtitleScale=1.0 |
| FUNC-SET-002 | P0 | 修改任一偏好 | 重建 AppSettings 实例 | 修改值持久化恢复 |
| FUNC-SET-003 | P0 | 默认设置 | 读取 mpvInitOptions | 含 cache=yes、cache-secs=30、demuxer-max-bytes=150MiB、hr-seek=yes、sub-scale=1.0、sub-auto=fuzzy |
| FUNC-SET-004 | P1 | cacheEnabled=false、preciseSeek=false | mpvInitOptions | cache=no、hr-seek=no |
| FUNC-SET-005 | P0 | advancedOptions 含 `hwdec=videotoolbox` | mpvInitOptions | 高级透传最后合并，可覆盖映射项（逃生舱语义） |
| FUNC-SET-006 | P1 | advancedOptions 含空行、`#` 注释、无 `=` 的行、空 key/空 value | parseAdvancedOptions | 全部跳过，仅返回合法 key=value |
| FUNC-SET-007 | P1 | advancedOptions 含非法 option（如 `foo=bar`） | 启动引擎 | 无效 option 静默跳过，引擎正常初始化 |
| FUNC-SET-008 | P1 | 修改 loopMode/语言偏好 | 观察 PlayerCore | 经 objectWillChange 实时同步到 core（无需重启 App） |
| FUNC-SET-009 | P1 | 切换 appLanguage=en | 观察界面与 AppleLanguages | SwiftUI 界面即时切换英文；AppleLanguages 写入，系统控件下次启动生效；切回 system 时移除 AppleLanguages |
| FUNC-SET-010 | P2 | subtitleScale 改为 2.0 | 新开一个播放会话 | 字幕明显变大（重启播放会话后生效，非即时） |
| FUNC-SET-011 | P2 | hardwareDecoding 关闭 | 新开播放会话 | hwdec 链退化为 ["no"]，纯软解（mpv 日志可证） |

### 2.7 MPVCore：引擎、初始化与渲染（FUNC-MPV）

> 依据：`MPVController` 五步管线、`MPVPlaybackEngine`。需要 MPVBridge（真实 libmpv）的为集成测试。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-MPV-001 | P0 | MPVBridge 可用 | 创建 MPVController | 生命周期 created；mpv_create 成功 |
| FUNC-MPV-002 | P0 | 已创建 | 依次 setOption → installWakeupCallback → observe → initialize | lifecycle 单调推进 created→configured→callbackInstalled→observing→initialized |
| FUNC-MPV-003 | P0 | 已 initialized | 再调 setOption | 抛 `MPVError.alreadyInitialized` |
| FUNC-MPV-004 | P1 | 未 initialized | 读取 `handle` | 触发断言（开发期即暴露，属契约行为） |
| FUNC-MPV-005 | P0 | 正常环境 | 创建 MPVPlaybackEngine（默认链） | hwdec 依次尝试 videotoolbox-copy → no；首个被 mpv 接受即停；初始化成功 |
| FUNC-MPV-006 | P1 | 注入一个必然被拒绝的 hwdec 值（模拟） | 创建引擎 | 自动落到链上下一项；全部失败才抛错 |
| FUNC-MPV-007 | P1 | 引擎就绪 | terminate/deinit | mpv 句柄销毁，无崩溃无泄漏（配合 NF-MEM-001） |
| FUNC-MPV-008 | P0 | 引擎就绪，本地 mp4 | loadFile → 观察事件 | 收到 fileLoaded、durationChanged、positionChanged 持续上报、trackListChanged |
| FUNC-MPV-009 | P0 | 播放至结束 | 观察 endFile | reason 映射为 .eof（App 层据此清断点） |
| FUNC-MPV-010 | P1 | 播放损坏/不支持文件 | loadFile | endFile reason=.error；App 层 OSD「播放失败，无法解码该文件」（5s） |
| FUNC-MPV-011 | P1 | 播放中 | 观察 video-params | videoSizeChanged 上报正确宽高（驱动自动横屏判定） |
| FUNC-MPV-012 | P1 | 播放中 | setVideoEnabled(false) → (true) | vid=no 停视频解码（仍有声）→ vid=auto 恢复画面（后台纯音频机制） |
| FUNC-MPV-013 | P1 | 渲染上下文已建 | 暂停 6s 以上观察 DisplayLink | 暂停后 DisplayLink 停止省电；恢复播放立即重绘 |
| FUNC-MPV-014 | P2 | HDR(PQ/HLG) 样本 + EDR 屏真机 | 播放 | 色彩/亮度正确，无发灰（对照系统播放器效果） |
| FUNC-MPV-015 | P0 | vpsmb scheme | registerStreamProtocol 后 loadfile vpsmb:// URL | stream_cb open/read/seek/close 被调用，正常起播；重复注册同 scheme 自动跳过 |

### 2.8 缩略图预览与缓存（FUNC-THUMB）

> 依据：`ThumbnailExtractor`（独立 mpv 实例、软解、SW 渲染、maxWidth=160）、`ThumbnailCache`（LRU、容量 200、1s 时间桶、SHA256 key）、`AppModel.thumbnail/historyThumbnail`（串行抽帧链）。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-THUMB-001 | P0 | 本地视频已打开 | 拖动进度条 | 悬浮预览出现目标时间 + 抽帧图（80ms 防抖取图） |
| FUNC-THUMB-002 | P1 | 抽帧器创建失败（引擎异常） | 拖动进度条 | 静默降级：只显示目标时间，无图，不崩溃 |
| FUNC-THUMB-003 | P0 | ThumbnailCache 容量=200 | 写入第 201 条 | 最久未访问条目被淘汰，总数 ≤200 |
| FUNC-THUMB-004 | P1 | 已有缓存条目 | `image(for:)` 命中 | 返回数据且刷新修改时间（影响 LRU 排序） |
| FUNC-THUMB-005 | P1 | 同一文件 | 求 t=10.2 与 t=10.7 的 key | 同一时间桶（10s）命中同一 key；t=11.0 为不同 key |
| FUNC-THUMB-006 | P1 | 缓存目录被系统清空 | image(for:) | 返回 nil（不崩溃），重新抽帧落盘 |
| FUNC-THUMB-007 | P1 | 首页历史卡片 3 条以上无缓存 | 进入首页 | 抽帧请求串行执行（共享单个 historyExtractor，无并发 mpv 实例）；逐张补齐 |
| FUNC-THUMB-008 | P1 | 历史项为网络流 URL | 进入首页 | 不抽帧，显示占位图（film 图标） |
| FUNC-THUMB-009 | P1 | 关闭播放 | 检查 thumbnailExtractor | 当前文件抽帧器销毁（内存回落）；历史抽帧器保留复用 |

### 2.9 本地媒体源（FUNC-SRC-LOCAL）

> 依据：`LocalSource`、`AppModel` 本地根目录管理、`LocalFolderBrowserView`。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-SRC-LOCAL-001 | P0 | 浏览 tab | 「添加文件夹」→ 系统选择器授权一个含视频的文件夹 | 文件夹递归扫描出全部视频（按名称排序，跳过隐藏文件）并作为播放列表连播；文件夹出现在「本地」分组 |
| FUNC-SRC-LOCAL-002 | P1 | 已添加过同一文件夹 | 再次添加 | 去重不重复登记，直接播放 |
| FUNC-SRC-LOCAL-003 | P0 | 已添加文件夹 | 杀进程重启 App | 根目录经 bookmark 恢复，仍可直接浏览播放 |
| FUNC-SRC-LOCAL-004 | P1 | bookmark stale | 重启 App | 自动续期并回存新 bookmark |
| FUNC-SRC-LOCAL-005 | P1 | 添加一个不含视频的文件夹 | 添加 | OSD 提示「文件夹内没有视频文件」，不进入播放 |
| FUNC-SRC-LOCAL-006 | P1 | 根目录列表 | 左滑「移除」 | 入口消失，文件本身不删除，持久化 bookmark 同步移除 |
| FUNC-SRC-LOCAL-007 | P0 | 「文稿」入口 | 浏览 | 列出 App Documents 内容（Wi-Fi 上传/文件 App 拷贝的落点），目录优先排序，文件显示大小 |
| FUNC-SRC-LOCAL-008 | P1 | 本地目录浏览 | 排序菜单切换 名称/日期/大小 | 目录恒在前；文件按所选键排序（日期/大小降序） |
| FUNC-SRC-LOCAL-009 | P1 | 目录内有 3 个可播放文件 | 点第 2 个文件 | 以当前目录可播放文件为播放列表、从第 2 项开始连播 |
| FUNC-SRC-LOCAL-010 | P1 | 目录内无可播放文件 | 查看工具栏播放按钮 | 「全部播放」按钮禁用 |

### 2.10 SMB 媒体源与 vpsmb 流式播放（FUNC-SRC-SMB）

> 依据：`SMBSource`（AMSMB2）、`SMBReadStream`（信号量桥接阻塞读）、`AppModel` 的 vpsmb provider。需要 SMB 测试服务器。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-SRC-SMB-001 | P0 | 已配置可用 SMB 服务器 | 进入服务器浏览根目录 | 列出共享内目录与文件，目录优先、名称本地化排序 |
| FUNC-SRC-SMB-002 | P0 | 浏览到视频文件 | 点击播放 | resolvePlaybackURL 返回 `vpsmb://host/share/path`；mpv 经 stream_cb 流式起播（不整文件下载，大文件秒级起播） |
| FUNC-SRC-SMB-003 | P0 | SMB 播放中 | 拖动进度条 seek | stream seek 懒寻址 + 下一条 read 生效；配合 mpv demuxer cache 可流畅拖动 |
| FUNC-SRC-SMB-004 | P1 | SMB 播放中 | 换集/停止 | `cancel()` 置标记并断开连接，在途 read 立即失败返回，不卡死主线程/demux 线程 |
| FUNC-SRC-SMB-005 | P1 | 文件名含中文/空格 | 浏览并播放 | vpsmb URL 正确编码/解码（parse 还原 path），正常播放 |
| FUNC-SRC-SMB-006 | P0 | 凭证错误（密码错） | 浏览服务器 | 错误映射为 authenticationFailed；界面显示「认证失败，请检查用户名和密码」 |
| FUNC-SRC-SMB-007 | P1 | 主机不可达（错误 IP/关机） | 浏览 | connectionFailed 错误文案含主机信息，可重试 |
| FUNC-SRC-SMB-008 | P1 | 匿名共享（无账号密码） | 添加时不填凭证并浏览 | 正常列出与播放 |
| FUNC-SRC-SMB-009 | P1 | 非 445 端口 SMB 服务 | 添加时指定端口 | 连接使用指定端口，浏览播放正常 |
| FUNC-SRC-SMB-010 | P1 | 浏览期间服务器断网 | 浏览子目录 | 报「目录读取失败」类错误，App 不崩溃，返回上级可重试 |

### 2.11 WebDAV 媒体源（FUNC-SRC-WEBDAV）

> 依据：`WebDAVSource`（自研 PROPFIND Depth:1 + multistatus 解析）、`RemoteServerStore.makeSource`（443→https，其余 http）。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-SRC-WEBDAV-001 | P0 | 可用 WebDAV 服务器 | 浏览根集合 | PROPFIND 请求 Depth:1、显式 prop 列表；返回条目剔除自身集合；目录优先排序 |
| FUNC-SRC-WEBDAV-002 | P0 | 浏览到视频 | 点击播放 | 返回完整 http(s) 直链交 mpv 播放（不经 stream_cb），支持 range seek |
| FUNC-SRC-WEBDAV-003 | P0 | 服务器开启 Basic Auth | 带正确凭证浏览/播放 | 首次挑战即提交凭证（previousFailureCount==0）；浏览成功；播放 URL 凭证百分号编码嵌入 userinfo |
| FUNC-SRC-WEBDAV-004 | P0 | 凭证错误 | 浏览 | 401/403 映射 authenticationFailed，显示「认证失败，请检查用户名和密码」 |
| FUNC-SRC-WEBDAV-005 | P1 | 服务器返回 404/500，或不可达/超时 | 浏览 | 前者显示 invalidResponse("HTTP {code}")；后者统一映射 connectionFailed |
| FUNC-SRC-WEBDAV-006 | P1 | multistatus XML 命名空间前缀为 D:/dav:/ns0:/无前缀变体 | 解析（单测构造样本） | 按 local name 小写匹配，均解析成功 |
| FUNC-SRC-WEBDAV-007 | P1 | href 为绝对 URL/绝对路径/相对路径、含百分号编码或未编码中文 | 解析（单测构造样本） | 均解析为相对 baseURL 的已解码绝对路径 |
| FUNC-SRC-WEBDAV-008 | P1 | 条目 propstat 含 200 与 404 两组 | 解析 | 仅 200 的 propstat 生效 |
| FUNC-SRC-WEBDAV-009 | P1 | 文件路径含空格/中文/特殊字符 | 播放 | 逐段百分号编码（保留分隔符），URL 正确可播 |
| FUNC-SRC-WEBDAV-010 | P2 | 添加服务器时根路径填 `dav`（无前导斜杠） | 保存 | 自动补为 `/dav`；端口 443 用 https、其余用 http 组 baseURL |

### 2.12 服务器存储与 Keychain（FUNC-STORE）

> 依据：`RemoteServerStore`、`KeychainHelper`、`AddServerView.canSave`。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-STORE-001 | P0 | 添加一台 SMB 服务器（含密码） | 保存后重启 App | 元数据（UserDefaults）恢复；密码从 Keychain 读回，可直接浏览 |
| FUNC-STORE-002 | P0 | 编辑已有服务器，密码留空 | 保存 | 密码保留旧值（「留空表示不变」）；填新密码则新密码生效 |
| FUNC-STORE-003 | P1 | 删除服务器 | 删除 | 元数据移除且 Keychain 密码一并删除 |
| FUNC-STORE-004 | P1 | 添加表单：主机为空 / 端口非数字 / 端口 0 或 70000 / SMB 共享名为空 | 观察保存按钮 | 均不可保存（canSave=false）；WebDAV 根路径可空 |
| FUNC-STORE-005 | P1 | 表单中切换 SMB↔WebDAV 类型 | 观察端口 | 端口仍为旧类型默认值时自动跟随（445↔443）；用户手改过则不跟随 |
| FUNC-STORE-006 | P2 | 名称为空 | 保存 | 显示名回退为 host |

### 2.13 系统集成（FUNC-INT）

> 依据：`AudioSessionManager`、`NowPlayingController`、`OrientationController`、`PiPController`、`WiFiUploadServer`、`RuntimeLocalization`。多数需真机手动。

| 编号 | 优先级 | 前置条件 | 步骤 | 预期结果 |
|---|---|---|---|---|
| FUNC-INT-001 | P0 | 播放中 | 锁屏/控制中心查看并操作 | 显示标题、时长、进度；播放/暂停/上下集/±15s/进度拖动/倍速指令均生效；正常推进靠 playbackRate 外推，仅漂移 >3s 时重刷 nowPlayingInfo |
| FUNC-INT-002 | P1 | 关闭播放 | 查看锁屏 | NowPlaying 信息清空，playbackState=stopped |
| FUNC-INT-003 | P0 | 播放中 | 来电/闹钟中断 | 自动暂停；中断结束且系统建议恢复时，仅当中断前在播放才自动续播 |
| FUNC-INT-004 | P0 | 暂停状态下来电 | 挂断 | 不自动恢复播放 |
| FUNC-INT-005 | P0 | 插耳机（有线/蓝牙）播放中 | 拔耳机/断连 | 自动暂停（oldDeviceUnavailable）；路由切换过程不崩溃 |
| FUNC-INT-006 | P0 | 非播放界面（iPhone） | 旋转设备 | 仅竖屏；iPad 全方向 |
| FUNC-INT-007 | P0 | 打开横屏视频（autoRotateLandscape=on） | 进入播放 | 自动转横屏，每次播放只自动一次；手动转回竖屏后不再强制 |
| FUNC-INT-008 | P1 | 方向锁定开启 | 旋转设备 | 方向不变；退出播放后锁定解除、收回竖屏（iPhone） |
| FUNC-INT-009 | P1 | 播放页 | 点方向切换按钮 | 竖⇄横切换；方向锁/手势锁定时按钮禁用 |
| FUNC-INT-010 | P0 | 支持 PiP 的设备，播放中 | 点 PiP 按钮 | 进入画中画，画面持续更新（GLES 读回喂 AVSampleBufferDisplayLayer） |
| FUNC-INT-011 | P1 | PiP 中 | 系统 PiP 的播放/暂停/快进快退 | 与 core 状态同步（setPlaying/skipByInterval 回调生效） |
| FUNC-INT-012 | P1 | PiP 中 | 关闭 PiP / 点恢复 | 帧读回停止、displayLayer 清空；恢复回播放页 |
| FUNC-INT-013 | P2 | 不支持 PiP 的设备/模拟器 | 观察顶栏 | PiP 按钮不出现（pip=nil） |
| FUNC-INT-014 | P0 | Wi-Fi 上传页 | 开启开关 | 服务启动，显示 http://IP:端口（端口 1111–9999）与 4 位安全码 |
| FUNC-INT-015 | P1 | 服务运行中 | 停止再启动 / 12 小时后（或改系统时间模拟） | 端口在 12h 有效期内复用；过期自动重摇 |
| FUNC-INT-016 | P1 | 端口被占用 | 启动服务 | 自动换新随机端口重试，最多 3 次；仍失败显示 lastError |
| FUNC-INT-017 | P1 | 离开 Wi-Fi 上传页 / App 进后台 | 观察服务 | 自动停止；回前台时仅当用户曾开启才恢复（restoreIfNeeded） |
| FUNC-INT-018 | P1 | 播放页可见 | 闲置 3 分钟以上 | 屏幕不自动熄灭（isIdleTimerDisabled）；退出播放页恢复 |

---

## 3. UI 测试用例

> 通用检查点（每个视图都适用，不再逐条重复）：深色影院风（纯黑底 + 玻璃拟态面板）渲染正常；中文/英文文案无截断、无未翻译 key 残留；无障碍（VoiceOver 基本可朗读主要按钮）。

### 3.1 RootTabView（UI-ROOT）

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| UI-ROOT-001 | P0 | 启动 App | 三 tab「播放/浏览/设置」显示，图标正确，默认在「播放」 |
| UI-ROOT-002 | P0 | 打开任意视频 | 播放器以 fullScreenCover 覆盖整个 TabView（底部 tab 不可见不可点）；关闭后回到原 tab |

### 3.2 HomeView（UI-HOME）

| 编号 | 优先级 | 前置 | 步骤 | 预期结果 |
|---|---|---|---|---|
| UI-HOME-001 | P0 | 无历史 | 进入首页 | 空状态显示「暂无播放记录」+「打开本地文件」「添加 URL」两个引导按钮 |
| UI-HOME-002 | P0 | 有历史 | 进入首页 | 16:9 缩略图网格，卡片含底部橙色进度条、标题（最多 2 行）、相对时间、「位置 / 时长」 |
| UI-HOME-003 | P0 | 有历史 | 点卡片 | 从断点续播（见 FUNC-RESUME-001） |
| UI-HOME-004 | P1 | 有历史 | 长按卡片 → 删除记录 | 该卡片消失，持久层同步删除 |
| UI-HOME-005 | P1 | 有历史 | 点右上角垃圾桶 → 确认清除全部 | 全部历史清空；取消则不删 |
| UI-HOME-006 | P0 | 空状态 | 「打开本地文件」/「添加 URL」 | 前者弹系统文件选择器（mkv/avi 等扩展可见），选中即播；后者仅接受 http/https，非法输入时「打开」禁用 |
| UI-HOME-007 | P1 | 历史卡片无缓存缩略图 | 进入首页 | 先占位图，抽帧完成后替换（串行，不卡顿列表滚动） |

### 3.3 媒体源浏览（UI-BROWSE）

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| UI-BROWSE-001 | P0 | 进入「浏览」tab | 「本地」分组（文稿 + 已授权文件夹 + 添加文件夹 + 打开单个文件）与「网络」分组（Wi-Fi 上传 + 服务器列表 + 添加服务器 + 添加 URL）展示正确 |
| UI-BROWSE-002 | P1 | 服务器列表 | 每行显示名称 + host 副标题、类型图标（SMB=外接存储/WebDAV=地球）；左滑出现「编辑/删除」 |
| UI-BROWSE-003 | P0 | 进入远端服务器 | 加载中转圈 → 目录列表（目录 film/waveform/doc 图标、修改时间、文件大小）；空目录显示「空文件夹」；失败显示「无法读取目录」+ 重试按钮 |
| UI-BROWSE-004 | P1 | 远端目录 | 点目录下钻，标题为目录名；返回上级正常 |
| UI-BROWSE-005 | P1 | 远端/本地目录中 other 类型文件 | 置灰不可点（无点击行为） |
| UI-BROWSE-006 | P1 | 本地文件夹浏览 | 工具栏有排序菜单与「全部播放」；点文件以目录为播放列表连播 |
| UI-BROWSE-007 | P1 | 「添加文件夹」授权后 | 根目录出现在列表并可左滑「移除」 |

### 3.4 AddServerView（UI-ADDSV）

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| UI-ADDSV-001 | P0 | 浏览页「添加服务器」 | 表单含类型 Picker（SMB/WebDAV）、名称/主机/端口/共享名(根路径)、用户名/密码；新增时密码占位「可选」 |
| UI-ADDSV-002 | P1 | 切换类型 SMB→WebDAV | 第 4 项标签由「共享名」变「根路径」 |
| UI-ADDSV-003 | P1 | 编辑已有服务器 | 标题「编辑服务器」，字段预填，密码占位「留空表示不变」 |
| UI-ADDSV-004 | P0 | 填完整并保存 | 返回浏览页，新服务器出现；密码入 Keychain（非法输入时保存禁用见 FUNC-STORE-004） |

### 3.5 PlayerView 与手势（UI-PLAY）

> 手势用例全部需真机验证（模拟器手势注入不可信）。横滑满幅秒数默认 90s（设置 30–180 可调）。

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| UI-PLAY-001 | P0 | 打开视频 | 渲染层画面正常；顶部栏（返回/手势锁/方向锁/标题/PiP/音轨/字幕）+ 底部控制条显示，3.5s 无操作且播放中自动隐藏 |
| UI-PLAY-002 | P0 | 单击屏幕 | 控制条显隐切换（0.2s 淡入淡出） |
| UI-PLAY-003 | P0 | 双击屏幕 | 播放⇄暂停切换，OSD 显示「暂停/播放」；loading/stopping 状态下双击无效且不显示误导 OSD |
| UI-PLAY-004 | P0 | 横滑 1/2 屏宽（默认设置） | seek 预览目标 = 起点 ±45s，OSD 显示「快进/快退 Ns ⇒ mm:ss」；松手后执行 seek |
| UI-PLAY-005 | P0 | 横滑 seek 超过片头/片尾 | 目标被钳制在 [0, duration] |
| UI-PLAY-006 | P0 | 左半屏竖滑 | 屏幕亮度变化，OSD「亮度 N%」 |
| UI-PLAY-007 | P0 | 右半屏竖滑 | 音量变化（0–100 钳制），OSD「音量 N%」 |
| UI-PLAY-008 | P1 | 设置开启「交换左右半屏」后重复 006/007 | 左音量/右亮度 |
| UI-PLAY-009 | P1 | 斜向滑动 | 首次超阈值时锁轴：只响应主导方向，不回摆 |
| UI-PLAY-010 | P0 | 双指捏合/张开 | 画面 1.0–4.0× 缩放，松手 OSD「缩放 N×」或「原始大小」 |
| UI-PLAY-011 | P0 | 长按 0.5s | 提速至设置值（默认 2×），顶部显示「2× 播放中」胶囊横幅；松开恢复原速 |
| UI-PLAY-012 | P0 | 点手势锁 | OSD「手势已锁定」，此后双击/滑动/缩放/长按全部失效，仅单击显隐控制条可用；方向同时锁定；再点解锁恢复 |
| UI-PLAY-013 | P1 | 手势锁定状态 | 方向锁按钮与方向切换按钮禁用且置灰（防矛盾状态） |
| UI-PLAY-014 | P0 | 底部 ±10s 按钮 | 各 seek ±10s 并显示对应 OSD |
| UI-PLAY-015 | P0 | 播放列表 3 项 | 上一首/下一首按钮按 canPlayPrevious/Next 正确启用禁用并切集 |
| UI-PLAY-016 | P0 | 倍速菜单 | 档位 0.5/0.75/1.0/1.25/1.5/2/3/4× 可选，当前档打勾，OSD 提示 |
| UI-PLAY-017 | P1 | 拖动进度条 | 悬浮预览显示目标时间 + 缩略图；松手 seek；拖动期间控制条不自动隐藏 |
| UI-PLAY-018 | P1 | 暂停状态静置 >3.5s | 控制条不自动隐藏（仅 playing 时隐藏） |
| UI-PLAY-019 | P1 | 播放中 | 状态栏随控制条隐藏；Home Indicator 延迟隐藏，上滑不立即退出 |
| UI-PLAY-020 | P1 | loading 状态 | 中央转圈 +「加载中…」 |

### 3.6 SettingsView（UI-SET）

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| UI-SET-001 | P0 | 进入设置 | 分组完整：通用/播放/字幕与音轨/字幕外观/手势/解码/网络缓存/高级/关于 |
| UI-SET-002 | P1 | 修改任一开关/Picker/Stepper | 立即持久化（杀进程重进保持），Stepper 范围正确（seek 30–180 步进 30；缓存 5–300s 步进 5；上限 32–1024MB 步进 32） |
| UI-SET-003 | P1 | 首选字幕/音轨语言页 | 优先级列表可左滑删除；下方常用语言点击追加到末尾；空列表显示「未设置语言偏好」 |
| UI-SET-004 | P1 | 高级 mpv 透传编辑框 | 等宽字体、无自动纠正；非法行静默跳过（FUNC-SET-006/007） |
| UI-SET-005 | P2 | 关于 → 开源许可证 | mpv/FFmpeg/libass/libplacebo/FreeType/FriBidi/HarfBuzz/libsmb2/AMSMB2 等条目与 LGPL 声明文本完整显示 |
| UI-SET-006 | P1 | 切换语言 | 设置页与各 tab 即时切换语言，footer 说明文案同步 |

### 3.7 WiFiUploadView（UI-WIFI）

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| UI-WIFI-001 | P0 | 进入页面开启开关 | 显示等宽字体地址（可选中复制）+ 复制按钮 + 安全码；复制成功 OSD「已复制」 |
| UI-WIFI-002 | P1 | 服务启动失败（端口重试耗尽） | 页面红色显示 lastError（服务自动停止/恢复见 FUNC-INT-017） |

### 3.8 适配性（UI-ADAPT）

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| UI-ADAPT-001 | P0 | iPad 上走查首页/浏览/设置/播放页 | 网格自适应列数正常、无布局挤压；非播放界面全方向，退出播放后保持全方向（不强制收回竖屏） |
| UI-ADAPT-002 | P1 | 最小屏 iPhone（SE 尺寸）走查 | 播放页顶部栏/底部控制条不重叠不截断 |
| UI-ADAPT-003 | P1 | 系统切浅色模式 | App 内页面保持深色影院风（preferredColorScheme(.dark)），无半白半黑混搭 |
| UI-ADAPT-004 | P1 | 动态字体调至最大辅助尺寸 | 首页/设置/浏览主要文案可读、不严重截断（播放页控制区允许紧凑但按钮可点） |
| UI-ADAPT-005 | P1 | 播放页横⇄竖旋转（含刘海/Dynamic Island 机型横屏） | 控制条布局随方向调整并避开安全区，渲染层铺满；手势半屏判定按当前宽度重新计算 |
| UI-ADAPT-006 | P1 | 英文界面全量走查 | 无中文残留（L() 漏 key 会显示原文），无文案溢出 |

---

## 4. 流程（端到端）测试用例

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| E2E-001 | P0 | 首次启动 → 浏览 tab → 添加 SMB 服务器（含凭证）→ 进入浏览 → 播放 mkv → 拖到中段 → 关闭播放器 → 杀进程 → 重启 → 首页点历史卡片 | 全流程无阻断；重启后从断点续播并恢复上次音轨/字幕轨；OSD 提示续播位置 |
| E2E-002 | P0 | 系统文件 App 对一个 mkv 选「打开方式 → VistaPlayer」 | App 拉起并直接全屏播放（onOpenURL → handleIncomingURL） |
| E2E-003 | P0 | Mac 隔空投送一个视频到设备 → 选 VistaPlayer 打开 | 同上，接收后直接播放，退出后首页出现历史记录 |
| E2E-004 | P0 | 本地视频播放中 → 退到后台 1 分钟（听声音）→ 回前台 | 后台期间纯音频继续（视频解码停止省电）；回前台 1–2s 内画面恢复、进度连续 |
| E2E-005 | P0 | 浏览 tab → Wi-Fi 上传 → 浏览器输入地址 + 安全码 → 拖入一个 mp4 上传 → 回 App 浏览「文稿」→ 播放 | 文件完整落盘 Documents（大小一致），可直接播放，文件 App 中亦可见 |
| E2E-006 | P1 | 播放中开启 PiP → 回桌面用其他 App → PiP 窗口暂停/播放/快进 → 点恢复全屏 | PiP 全程画面更新、控制同步；恢复后播放页状态一致 |
| E2E-007 | P0 | 插耳机播放 → 来电接听 → 挂断 → 拔耳机 | 来电自动暂停 → 挂断自动续播 → 拔耳机暂停；全程无无声/卡死 |
| E2E-008 | P1 | 文件夹连播（3 个视频，列表循环）→ 播完一轮 → 验证回到第一部 | 连播/回绕正确；自然播完的文件断点被清除 |
| E2E-009 | P1 | 首页「添加 URL」输入局域网 HLS 地址 → 播放 → 拖动 seek → 关闭 | HLS 正常起播与 seek；历史记录以完整 URL 为键 |
| E2E-010 | P1 | WebDAV 服务器（Basic Auth）添加 → 浏览 → 播放 → 杀进程重启 → 从历史卡片重开 | 重启后 Keychain 凭证可用，直接续播；SwiftData 无明文密码 |
| E2E-011 | P1 | 播放中锁屏 30s → 解锁 | 锁屏期间音频继续（后台 audio 模式）；解锁后画面正常 |
| E2E-012 | P1 | 横屏视频打开 → 自动横屏 → 手动切竖屏 → 退出再进 | 每次播放只自动横屏一次；退出播放收回竖屏（iPhone） |
| E2E-013 | P2 | 首页历史卡片缩略图从无到有 → 杀进程重启 → 秒开显示 | 磁盘 LRU 缓存命中，重启后无需重新抽帧 |

---

## 5. 异常与边界用例

| 编号 | 优先级 | 前置 | 步骤 | 预期结果 |
|---|---|---|---|---|
| ERR-001 | P0 | — | 「添加 URL」输入 `notaurl`、`ftp://x/1.mp4`、空串 | 「打开」按钮禁用，无法提交 |
| ERR-002 | P0 | — | 打开一个 http 直链后断网 | 播放随缓存耗尽卡顿/失败，OSD 错误提示，App 不崩溃；恢复网络后可重开 |
| ERR-003 | P0 | SMB 凭证错误 | 浏览服务器 | 「认证失败，请检查用户名和密码」，可编辑服务器改密码后恢复 |
| ERR-004 | P0 | SMB 播放中拔掉服务器网线/关共享 | 播放中观察 | read 失败 → mpv 报错 → OSD「播放失败」，App 不死锁不崩溃（stream_cb cancel 路径正确） |
| ERR-005 | P1 | WebDAV 服务器自签证书 https | 浏览 | 连接失败（默认证书校验拒绝），错误文案可读，不静默放行 |
| ERR-006 | P1 | iOS 局域网权限被拒绝（首次弹窗选不允许） | 浏览 SMB / 启动 Wi-Fi 上传 | 连接失败提示可读；引导用户去系统设置开启（验证 NSLocalNetworkUsageDescription 文案存在） |
| ERR-007 | P1 | 空目录（本地/SMB/WebDAV 各一） | 进入 | 「空文件夹」占位视图，不崩溃 |
| ERR-008 | P1 | >4GB 大文件（本地与 SMB 各一） | 播放 + 拖动 seek | 正常起播（SMB 走流式不下载）；seek 后 3s 内恢复画面；无内存暴涨 |
| ERR-009 | P1 | 损坏视频（截断的 mp4）、扩展名 .mkv 但内容是文本 | 播放 | endFile error → OSD「播放失败，无法解码该文件」，UI 停在播放页由用户关闭 |
| ERR-010 | P0 | Wi-Fi 上传中关闭手机 Wi-Fi / App 进后台 | 浏览器端观察 | 上传中断、连接断开；App 侧服务停止，不残留句柄；半成品文件以实际落盘字节为准 |
| ERR-011 | P1 | Wi-Fi 上传：安全码错误 | 浏览器提交错误安全码 | 拒绝访问，无法列目录/上传 |
| ERR-012 | P1 | Wi-Fi 上传：文件名含中文/emoji/超长名/路径穿越尝试（`../`） | 上传/新建文件夹 | 服务端路径校验拒绝越界写入，文件不落到 Documents 之外 |
| ERR-013 | P1 | 设备存储将满 | 播放 + Wi-Fi 上传大文件 + 缩略图缓存写入 | 写盘失败静默降级（缓存写入失败不崩溃）；上传失败有提示 |
| ERR-014 | P1 | 历史 bookmark 指向已删除文件 | 点历史卡片 | 打开失败有 OSD 提示，不崩溃；记录可手动删除 |
| ERR-015 | P1 | 播放中收到内存警告（Xcode 模拟） | 观察 | 不崩溃；缩略图等可回收资源释放 |
| ERR-016 | P2 | 播放列表中混有一个坏文件（连播模式） | 播到坏文件 | 该项 error 不连播、状态回收 idle（已知行为基线：需人工重选下一项），不崩溃 |

---

## 6. 非功能测试

### 6.1 内存与泄漏（NF-MEM）

> 工具：Xcode Memory Graph、Instruments Leaks/Allocations。重点关注 mpv 实例生命周期、抽帧链、stream_cb 线程。

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| NF-MEM-001 | P0 | 连续打开/关闭 20 个不同视频，Memory Graph 检查 | MPVController/mpv 句柄/render context 数量不随次数增长；每次关闭后引擎相关对象释放 |
| NF-MEM-002 | P0 | 播放中反复拖动进度条 100 次（触发缩略图抽帧） | ThumbnailExtractor 仅 1 个实例；防抖 task 无堆积；内存稳定 |
| NF-MEM-003 | P0 | 首页 20 条历史记录触发串行抽帧链 | 同一时刻仅 1 个 historyExtractor；链式 Task 无泄漏（Memory Graph 无 Task 堆积） |
| NF-MEM-004 | P0 | SMB 播放 10 分钟后停止，反复 5 轮 | SMBReadStream/SMB2Manager 连接全部断开释放；无 demux 线程残留阻塞（采样主线程与 demux 线程确认无 semaphore 死等） |
| NF-MEM-005 | P1 | PiP 进出 20 次 | CVPixelBuffer/formatDescription 无泄漏；displayLayer 正常 flush |

### 6.2 性能（NF-PERF）

> 工具：XCTest Metric（XCTClockMetric/XCTMemoryMetric）、Instruments Time Profiler。基线在 Release 构建 + 真机上记录，后续版本对比回归。

| 编号 | 优先级 | 步骤 | 预期结果（基线建议值，首测后校准） |
|---|---|---|---|
| NF-PERF-001 | P1 | 冷启动到首页可交互 | ≤2s（iPhone 近三代机型） |
| NF-PERF-002 | P0 | 点击本地 1080p mp4 到首帧画面 | ≤1.5s |
| NF-PERF-003 | P0 | 点击 SMB 1080p mkv 到首帧（局域网正常带宽） | ≤3s（stream_cb 建连 + mpv 预读） |
| NF-PERF-004 | P1 | SMB 播放中 seek 到未缓存位置 | 画面恢复 ≤2s |
| NF-PERF-005 | P1 | 缩略图抽帧单帧耗时（1080p） | 缓存未命中 ≤300ms；命中即时 |
| NF-PERF-006 | P1 | 4K HEVC 硬解播放 10 分钟 | 全程不掉帧；内存峰值不持续爬升（videotoolbox-copy 回传内存可接受）；机身温升正常 |

### 6.3 稳定性（NF-STAB）

| 编号 | 优先级 | 步骤 | 预期结果 |
|---|---|---|---|
| NF-STAB-001 | P0 | 1080p 本地视频连续播放 2 小时 | 无崩溃、无音画失步、内存无持续爬升 |
| NF-STAB-002 | P0 | 快速连击：以 1s 间隔连续打开/关闭 30 个不同文件 | 无崩溃；状态机不错乱；无引擎实例泄漏 |
| NF-STAB-003 | P1 | 播放中快速反复 seek（每秒一次 × 60） | 无崩溃无死锁（SMB stream_cb 场景同样跑一遍） |
| NF-STAB-004 | P1 | 播放中反复前后台切换 50 次 | 纯音频切换/恢复每次正确；无 GPU 后台调用崩溃（重点：后台任何 GLES 调用会被系统杀死） |
| NF-STAB-005 | P1 | SMB 播放中网络抖动（Network Link Conditioner 丢包/高延迟 10 分钟） | 缓冲后恢复或给出错误提示，不死锁 |

---

## 7. 测试执行矩阵

### 7.1 用例 ID 规则

`{类型}-{模块}-{序号}`，三位数字连续编号：

| 类型前缀 | 含义 |
|---|---|
| FUNC | 功能测试（含核心逻辑与集成行为） |
| UI | 界面与交互测试 |
| E2E | 端到端流程测试 |
| ERR | 异常与边界测试 |
| NF | 非功能测试（MEM 内存 / PERF 性能 / STAB 稳定性） |

模块前缀：CORE（状态机/播放控制）、LOOP（连播循环）、TRACK（轨道级联）、SUB（字幕匹配）、RESUME（断点续播）、SET（设置映射）、MPV（引擎/渲染/stream_cb）、THUMB（缩略图）、SRC-LOCAL / SRC-SMB / SRC-WEBDAV（媒体源）、STORE（服务器存储）、INT（系统集成）、ROOT / HOME / BROWSE / ADDSV / PLAY / SET / WIFI / ADAPT（各视图）。

### 7.2 优先级定义

| 级别 | 定义 | 回归要求 |
|---|---|---|
| P0 | 核心链路阻断级：播放、续播、SMB 流式、手势主路径、数据安全 | 每次发布前 100% 通过 |
| P1 | 重要功能与主要异常路径 | 每次发布前执行，允许有已评审的豁免 |
| P2 | 边界、体验细节、低频路径 | 版本里程碑执行 |

### 7.3 自动化覆盖建议

| 分组 | 用例数 | 建议执行方式 |
|---|---|---|
| FUNC-CORE / LOOP / TRACK / SUB / SET | 59 | **全自动化**：PlayerKit 现有 XCTest 基础上补齐（MockEngine / 纯函数），CI 每次提交跑 |
| FUNC-SRC-LOCAL / STORE（解析与模型部分） | 16 中的大部分 | 可自动化（临时目录 + UserDefaults/Keychain 测试实例） |
| FUNC-SRC-SMB / WEBDAV | 20 | 解析层（URL 编解码、multistatus、错误映射）自动化；连通性用例跑在带测试服务器的 CI 或每日定时任务 |
| FUNC-MPV / THUMB | 24 | MPVCore 集成测试（需 MPVBridge），模拟器可跑大部分；HDR/DisplayLink 省电真机手动 |
| FUNC-RESUME / INT | 30 | App 层无测试 target：建议新增 App 单元测试 target 覆盖 AppModel 纯逻辑（断点窗口、key 生成、端口/安全码）；音频中断/PiP/方向/后台**真机手动** |
| UI 全部 | 54 | 布局/存在性检查可 XCUITest；**PlayerView 手势、适配走查以手动为主**（模拟器手势注入不可信，源码中已有实测注释佐证） |
| E2E / ERR | 29 | 手动（E2E-001 与 E2E-004 可作为 XCUITest 冒烟候选） |
| NF | 16 | Instruments + XCTest Metric 半自动；每版本基线对比 |

### 7.4 统计总览

| 章节 | 前缀 | 用例数 | P0 | P1 | P2 |
|---|---|---|---|---|---|
| 2.1 状态机与播放控制 | FUNC-CORE | 19 | 8 | 11 | 0 |
| 2.2 连播与循环 | FUNC-LOOP | 7 | 5 | 2 | 0 |
| 2.3 轨道与语言级联 | FUNC-TRACK | 13 | 6 | 6 | 1 |
| 2.4 字幕匹配 | FUNC-SUB | 9 | 3 | 6 | 0 |
| 2.5 断点续播与历史 | FUNC-RESUME | 12 | 6 | 6 | 0 |
| 2.6 设置与 mpv 映射 | FUNC-SET | 11 | 4 | 5 | 2 |
| 2.7 MPVCore 引擎与渲染 | FUNC-MPV | 15 | 7 | 7 | 1 |
| 2.8 缩略图与缓存 | FUNC-THUMB | 9 | 2 | 7 | 0 |
| 2.9 本地源 | FUNC-SRC-LOCAL | 10 | 3 | 7 | 0 |
| 2.10 SMB 源与流式播放 | FUNC-SRC-SMB | 10 | 4 | 6 | 0 |
| 2.11 WebDAV 源 | FUNC-SRC-WEBDAV | 10 | 4 | 5 | 1 |
| 2.12 服务器存储与 Keychain | FUNC-STORE | 6 | 2 | 3 | 1 |
| 2.13 系统集成 | FUNC-INT | 18 | 8 | 9 | 1 |
| **功能测试小计** | | **149** | | | |
| 3.1–3.8 UI 测试 | UI-* | 54 | | | |
| 4. 端到端 | E2E | 13 | | | |
| 5. 异常与边界 | ERR | 16 | | | |
| 6. 非功能 | NF-* | 16 | | | |
| **总计** | | **248** | | | |

### 7.5 已知测试基建缺口（建议补齐）

1. **App 层无测试 target**：FUNC-RESUME/FUNC-STORE/Wi-Fi 端口与安全码逻辑（`WiFiUploadServer.currentPort`/`isValidCode` 已设计成可注入依赖，天然可测）应新建 `VistaPlayerTests` target 覆盖。
2. **XCUITest target 缺失**：建议至少落地冒烟套件（启动 → 打开本地样本 → 播放/暂停 → 关闭）。
3. **CI 上的 SMB/WebDAV fixture**：建议用 Docker（samba + wsgidav）在 CI 起服务，把 FUNC-SRC-SMB/WEBDAV 的连通性用例纳入每日构建。
4. **测试媒体资产库**：需集中管理样本（多轨 mkv、ASS 特效字幕、4K HEVC、HDR、损坏文件、>4GB 文件、中文/空格命名），纳入版本管理或内网共享。
