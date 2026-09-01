# VistaPlayer for watchOS — 技术测试方案

> 版本：v1.0（基线：`VistaPlayer Watch App/` 当前源码，用例均已对照源码核对）
> 读者：测试工程师。本文档中的每条用例均可直接执行或转化为自动化脚本。
> 用例总数：**140 条**（功能 88 / UI 35 / 端到端 7 / 异常边界 5 / 非功能 5）。
> 与 iOS 端 `code/VistaPlayer/docs/TEST_PLAN.md` 同编号规则：`{FUNC|UI|E2E|ERR|NF}-{模块}-{三位序号}`。

---

## 1. 概述

### 1.1 测试目标

1. 验证 VistaPlayer watchOS App（watchOS 10+，`WKWatchOnly = YES` 独立手表 App）全部已交付功能符合源码实现的业务规则。
2. 保障核心链路质量：Mac HTTP Server → 扫描 → 下载 → 完整性校验 → 归档 → 播放（AVPlayer / FLACAudioPlayer 双路由）→ 断点续播 → 连播/循环/随机 → 后台音频。
3. 守住已修复缺陷不反弹：FLAC 进度 2 倍速 / seek 后飙到结尾、连播死循环（断点停在结尾 → 起播即 ended → 连锁跳过）、`fullScreenCover` 快照竞争。
4. 暴露非功能风险：后台音频保活、中断/路由恢复、长时播放内存、起播与切歌性能。
5. 为回归测试提供可复用、可追踪（用例 ID）的用例库，并标注与 `VistaPlayer Watch AppTests` 自动化用例的对应关系。

### 1.2 测试范围

| 层次 | 模块 | 说明 |
|---|---|---|
| 播放核心 | `WatchPlayerCore`（AVPlayer/FLAC 双路由状态机）、`FLACAudioPlayer`（AVAudioEngine 分块调度） | 集成测试为主，模拟器可跑，真机复核 |
| 纯逻辑层 | `WatchLyricsLoader`、`WatchArtworkLoader`、`WatchPlaylistStore`、`WatchHistoryStore`、`WatchAppSettings`、`WatchMediaFile`、`WatchStorageManager`、`WatchIntegrityChecker`、`WatchLocalization` | **已被 `VistaPlayer Watch AppTests` 覆盖（80 用例）** |
| 数据链路 | `WatchFileDownloadManager`（URLSession 3 并发）+ `scripts/vistaplayer-server.py`（`/api/files`、`/api/server`、静态文件） | 模拟器 + 真实 Mac Server |
| App 装配 | `WatchAppModel`（切歌/连播协调、熔断、断点清零、损坏阻断、重命名迁移） | 模拟器手动 + E2E |
| UI 层 | `WatchRootView`（4 Tab）、`WatchHomeView`、`WatchLibraryView`、`WatchPlayerView`、`WatchQueueView`、`WatchLyricsView`、`WatchVolumeView`、`WatchDownloadListView`、`WatchSettingsView`、`WatchLanguageView` | 模拟器手动为主；watchOS 上 XCUITest 手势注入不可信 |

明确不在本期范围：iOS App（`code/VistaPlayer/`，有独立测试方案）；Mac Server 脚本本身的单测（作为测试对端环境验证）；App Store 提审材料。

### 1.3 测试环境

| 项 | 配置 |
|---|---|
| Xcode | 最新稳定版（工程部署目标 watchOS 10.0，需同时在 watchOS 26 验证 —— 系统会给 `fullScreenCover` 叠加圆形 ✕，本 App 已用 `NavigationStack + toolbar(.hidden)` 去除） |
| 模拟器 | Apple Watch Ultra 3 (49mm)（当前环境主用）；建议补 1 台小尺寸（41/45mm）验证布局 |
| 真机（必做） | 至少 1 台 Apple Watch（验证后台音频保活、锁屏/垂腕、蓝牙路由、中断、表冠手感、真实 FLAC 解码 —— 这些在模拟器上不可信）+ 蓝牙耳机 1 副 |
| Mac Server | `python3 scripts/vistaplayer-server.py ~/Movies --port 8000`；另备 `python3 -m http.server 8000`（验证 HTML 目录列表 fallback 路径） |
| 样本文件 | mp4/mov（视频）、mp3（含 ID3 封面 + 无封面）、m4a、wav、flac（含 PICTURE 封面 + 无封面，44.1k/48k/96k）、ogg、opus、wma、ape、同名 `.lrc`（UTF-8 与 GB18030 各一）、伪装修改扩展名的文件（如 HTML 改名 .mp3）、0 字节文件、损坏 mp4（截断）、中文/空格/特殊字符文件名 |
| 网络工具 | Network Link Conditioner（弱网/断网模拟）；Mac 防火墙开关（模拟不可达） |
| 构建 | Debug 用于日常；Release 用于性能/稳定性基线 |

### 1.4 执行方式分类

| 分类 | 含义 | 工具/环境 |
|---|---|---|
| **自动化** | 已在 `VistaPlayer Watch AppTests` target 中实现并全绿（80 用例），每次构建执行 | `xcodebuild test -project VistaPlayer.xcodeproj -scheme "VistaPlayer Watch App" -destination 'platform=watchOS Simulator,name=Apple Watch Ultra 3 (49mm)'` |
| **自动化（待补）** | 逻辑可自动化但尚未写进测试 target，标注期望归属的测试类 | 同上，补充后迁入「自动化」 |
| **模拟器手动** | 在 watchOS 模拟器上人工走查（UI、下载链路、播放链路） | watchOS Simulator + Mac Server |
| **真机待人工** | 模拟器结果不可信，必须真机验证（后台保活、音频会话、蓝牙、中断、表冠、功耗发热） | Apple Watch 真机 + iPhone 配对 + Mac Server |

### 1.5 自动化用例对应表（VistaPlayer Watch AppTests，80 用例全绿）

| 测试文件 | 用例数 | 覆盖本文档编号 |
|---|---|---|
| `WatchLyricsLoaderTests.swift` | 13 | FUNC-LYRICS-001 ~ 007（解析/编码/查找顺序全覆盖） |
| `WatchPlaylistStoreTests.swift` | 16 | FUNC-PLAYLIST-001 ~ 010（beginPlayback/连播/循环/随机/索引钳制） |
| `WatchHistoryStoreTests.swift` | 9 | FUNC-HISTORY-001 ~ 004（upsert/上限/持久化/no-op） |
| `WatchIntegrityCheckerTests.swift` | 13 | FUNC-DL-006/007、ERR-003/004（magic 校验/manifest/指纹/综合判定） |
| `WatchStorageManagerTests.swift` | 6 | FUNC-STORAGE-001/002/004（归档/过滤 .unknown/列表） |
| `WatchAppSettingsTests.swift` | 7 | FUNC-SET-001/002/004/005/006/007（默认值/URL 拼合/持久化往返/语言） |
| `WatchMediaFileTests.swift` | 10 | FUNC-CORE-001/002/003（媒体类型判定/id 稳定性/大小格式化） |
| `FLACPositionTests.swift` | 4 | FUNC-CORE-016（进度实时推进/seek 后正确/暂停冻结/自然播完 ended） |
| `SanityTests.swift` | 2 | 冒烟（模块可达性） |

> 播放核心（AVPlayer 路由）、下载管理器、App 装配层与全部 UI 当前无自动化覆盖，以模拟器手动 + 真机待人工为主，是本用例库的重点执行区。

---

## 2. 功能测试用例

### 2.1 播放核心 WatchPlayerCore / FLACAudioPlayer（FUNC-CORE）

> 依据：`WatchPlayerCore.swift`（路由表 `route(for:)`、`open/play/pause/togglePause/seek/setRate/setVolume/stop/savePosition`）、`FLACAudioPlayer.swift`（分块调度 chunkFrames=11025、inFlightTarget=3、进度 = renderedFrames + 墙钟插值 + timelineGen 代数防污染）。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-CORE-001 | P0 | 视频扩展名路由 AVPlayer | 本地已有 mp4/m4v/mov/3gp 各一 | 逐个点击播放 | 均走 AVPlayer 路由；`isAudioOnly=false`；播放页挂 VideoPlayer（无唱片）；正常起播出声出画面 | 模拟器手动（类型判定自动化：WatchMediaFileTests.testFromFileVideoExtensions） |
| FUNC-CORE-002 | P0 | 原生音频扩展名路由 AVPlayer | 本地已有 mp3/m4a/aac/wav/m4b 各一 | 逐个点击播放 | 均走 AVPlayer 路由；`isAudioOnly=true`；播放页显示唱片舞台；正常起播 | 模拟器手动（WatchMediaFileTests.testFromFileAudioExtensions） |
| FUNC-CORE-003 | P0 | 非原生音频路由 FLACAudioPlayer | 本地已有 flac/ogg/oga/opus/wma/ape 各一 | 逐个点击播放 | 均走 flacFallback 路由；`isRateLocked=true`；可解码格式（flac/ogg/opus）正常起播 | 模拟器手动 + 真机待人工（真实解码） |
| FUNC-CORE-004 | P1 | 未知扩展名回落 AVPlayer 尝试 | 下载一个 .xyz 文件（归档进 Other，经 TestFlight 调试注入或改名绕过 .unknown 过滤后播放） | 调用 `player.open(file:)` | 先尝试 AVPlayer；失败则 `state=.error`、有 error 文案；不崩溃 | 自动化（待补）/ 模拟器手动 |
| FUNC-CORE-005 | P0 | 点击即播：open → loading → playing | 任一可播放文件 | 点击文件进入播放页 | 状态 idle→loading→（readyToPlay）→playing；期间显示「加载中…」toast；无需再点播放键 | 模拟器手动 |
| FUNC-CORE-006 | P0 | 起播断点恢复 | 文件有历史断点 position=60s | 从首页/媒体库点击该文件 | readyToPlay 后自动 seek 到 60s 附近继续播放；progress 从 60s 起走 | 模拟器手动 |
| FUNC-CORE-007 | P0 | togglePause 播放⇄暂停 | 播放中 | 点大白圆播放键两次 | playing→paused→playing；图标 play.fill⇄pause.fill 联动；FLAC/AVPlayer 两路由行为一致 | 模拟器手动 |
| FUNC-CORE-008 | P1 | ended 状态 togglePause 从头重播 | 让短音频自然播完（state=.ended） | 点播放键 | AVPlayer 路由 seek 到 0 后 play；FLAC 路由 playerNode.stop() + framePosition=0 + timelineGen+1 后从头播；progress 从 0 开始 | 模拟器手动（FLAC 侧自动化：FLACPositionTests.testNaturalPlaybackEndReachesEndedState） |
| FUNC-CORE-009 | P0 | seek(by:) 双向钳制 | 播放中，position=5s | `seek(by: -10)`；再 seek 到结尾后 `seek(by: +10)` | 分别钳制到 0 与 duration，不越界、不崩溃、不出现负时间 | 模拟器手动 |
| FUNC-CORE-010 | P0 | setRate 在 AVPlayer 路由生效 | 播放 mp3 | 依次 setRate(0.5/1.25/2.0) | `avPlayer.rate` 同步变化；实际听感变速；`playbackRate` 属性更新 | 模拟器手动 + 真机待人工（听感） |
| FUNC-CORE-011 | P0 | setRate 在 FLAC 路由只存值不生效 | 播放 flac | 调用 setRate(2.0) | `playbackRate=2.0` 仅保存；实际播放速度不变（不破音）；`isRateLocked=true` | 模拟器手动 |
| FUNC-CORE-012 | P1 | setVolume 钳制并双路由同步 | 播放中 | setVolume(-0.5) / setVolume(1.5) / setVolume(0.3) | volume 钳制到 0/1/0.3；AVPlayer 路由 `player.volume` 同步；FLAC 路由 engine 运行中 mainMixer 音量同步 | 模拟器手动 |
| FUNC-CORE-013 | P1 | position 周期刷新 | AVPlayer 路由播放中 | 观察 position | 每 0.5s 经 addPeriodicTimeObserver 刷新；进度条平滑推进 | 模拟器手动 |
| FUNC-CORE-014 | P0 | 损坏文件 AVPlayerItem.failed → error | 截断的 mp4（magic 头伪造通过校验但内容损坏） | 点击播放 | `state=.error`，`error` 非空，播放页显示错误 toast；不崩溃 | 模拟器手动 |
| FUNC-CORE-015 | P0 | FLAC 自然播完进入 ended | 短 flac（<10s） | 从头播放到结束 | 最后一个 chunk 的 completion 触发 `state=.ended`，轮询停止；App 层收到 .ended 进入连播流程 | 自动化（FLACPositionTests.testNaturalPlaybackEndReachesEndedState）+ 模拟器手动 |
| FUNC-CORE-016 | P0 | 【回归】FLAC 进度不 2 倍速、seek 后不飙结尾、暂停冻结 | flac 文件 | ① 从头播放 30s，记录 position；② seek 到 60s 再播 10s；③ 暂停 5s 再观察 | ① position≈30±2s（旧 bug：renderedFrames+playerTime 双算导致 ≈2 倍速）；② position 从 60s 起走（旧 bug：seek 后飙到结尾）；③ 暂停期间 position 不变。当前实现 = renderedFrames + 墙钟插值（progressAnchorWall），timelineGen 使 seek 前旧 chunk 回调不再污染进度 | 自动化（FLACPositionTests 全 4 例）+ 真机待人工抽测 |
| FUNC-CORE-017 | P0 | stop() 完整清理 | 播放中 | 调用 `stop()` | timeObserver 移除、avPlayer/item 置 nil、FLAC close()、backend=.none、state=.idle、position/duration/artwork/lyrics 归零；再次 open 其他文件正常 | 模拟器手动 |
| FUNC-CORE-018 | P1 | savePosition 守卫 | state=idle 或 error | 调用 `savePosition()` | 返回 nil（不产生断点写入） | 自动化（待补） |

### 2.2 播放队列与连播 WatchPlaylistStore + WatchAppModel（FUNC-PLAYLIST）

> 依据：`WatchPlaylistStore.swift`（beginPlayback/advanceToNext/retreatToPrev/rebuild）、`VistaPlayerApp.swift`（handlePlaybackEnded 熔断 + 断点清零、switchToTrack 前后台两路径）。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-PLAYLIST-001 | P0 | beginPlayback 按类型过滤定位 | 库内音频 3 + 视频 2 | 点击一个音频文件 | playlist.filter=.audio，队列只含 3 个音频，currentIndex 指向目标；点击视频则 filter=.video | 自动化（testBeginPlaybackLocatesFile） |
| FUNC-PLAYLIST-002 | P1 | beginPlayback 过滤不匹配回落 .all | 强制以 filter=.audio 调 beginPlayback 传入视频文件 | 执行 | 自动回落 filter=.all 重建队列并定位成功，返回 true | 自动化（testBeginPlaybackFallsBackToAllFilter） |
| FUNC-PLAYLIST-003 | P1 | beginPlayback 目标不存在返回 false | 构造不在 localFiles 的 WatchMediaFile | 调用 | 返回 false，currentIndex=nil，不崩溃 | 自动化（testBeginPlaybackWithMissingFileReturnsFalse） |
| FUNC-PLAYLIST-004 | P0 | loop.all 队尾环绕 | loopMode=.all，currentIndex=队尾 | `advanceToNext()` | currentIndex 环绕到 0，返回第 1 个文件 | 自动化（testAdvanceLoopAllWrapsAround） |
| FUNC-PLAYLIST-005 | P0 | loop.off 越尾停住 | loopMode=.off，currentIndex=队尾 | `advanceToNext()` | 返回 nil；**currentIndex 保持在尾部不置 nil**（修复后语义）；App 层 playNext 收到 nil 停住不换曲 | 自动化（testAdvanceLoopOffStopsAtEnd） |
| FUNC-PLAYLIST-006 | P0 | loop.one 重播当前 | loopMode=.one | 播完/点 ⏭ | advanceToNext 返回 current 本身；switchToTrack 判同 id → seek(0)+play 就地重播，sheet 不重建 | 自动化（testAdvanceLoopOneStaysInPlace）+ 模拟器手动 |
| FUNC-PLAYLIST-007 | P0 | 随机播放不选回当前 | shuffleEnabled=true，队列 ≥2 | 连续 advanceToNext 20 次 | 每次结果都不是当前项；currentIndex 随机跳转 | 自动化（testAdvanceShuffleNeverPicksCurrent） |
| FUNC-PLAYLIST-008 | P1 | 单文件队列随机安全 | 队列仅 1 个文件，shuffle 开 | advanceToNext | candidates 为空 → 返回 current，不崩溃不死循环 | 自动化（testEmptyAndUnattachedStoreBoundaries 覆盖边界） |
| FUNC-PLAYLIST-009 | P1 | retreatToPrev 对称语义 | 分别设 loop.off/.all/.one、shuffle 开 | 调 retreatToPrev | off：max(cur-1, 0) 不越界；all：0 越首环绕到队尾；one：返回 current；shuffle：随机另一个 | 自动化（testRetreat* 4 例） |
| FUNC-PLAYLIST-010 | P0 | 队列收缩时索引钳制 | 播放中删除排在当前之前的文件 | 触发 localFiles 变化 → rebuild(preserveCurrent: true) | 当前文件仍在队列 → 保持指向；索引越界 → 钳制到最近有效位置 min(idx, count-1)；队列空 → currentIndex=nil | 自动化（testCurrentIndexClampedWhenQueueShrinks）+ 模拟器手动 |
| FUNC-PLAYLIST-011 | P0 | 【连播防护①】自然播完断点清零 | 音频 A 自然播完，触发 .ended | 查看 history 中 A 的 position | handlePlaybackEnded 先把 A 的断点 record(position: 0)，再连播下一首；下次点播 A 从头播 | 模拟器手动 |
| FUNC-PLAYLIST-012 | P0 | 【连播防护③】连续秒切熔断 | 队列前 3 个均为「起播即 ended」的异常文件（如 0.x s 超短音频） | 点播第 1 个，观察连播 | 相邻 ended 间隔 <3s 累计 3 次后停止连播，errorMessage=「多首文件连续播放失败，已停止自动连播」；不无限环绕 | 模拟器手动 |
| FUNC-PLAYLIST-013 | P1 | 后台连播直接换流不弹 UI | 播放页已关闭、后台音频开启、音频播放中 | 等当前曲自然播完 | switchToTrack 走后台路径：保存旧进度（非 .ended 时）→ `player.open(新曲, resumeFrom: 0)`；不弹 fullScreenCover；锁屏 Now Playing 标题切换 | 真机待人工 |
| FUNC-PLAYLIST-014 | P1 | 前台连播 sheet 重建换曲 | 播放页在前台，当前曲自然播完 | 观察 | selectedPlayFile nil→异步赋值，播放页以新文件重建，新曲从头播；旧页 onDisappear 不打断新流 | 模拟器手动 |

### 2.3 LRC 歌词 WatchLyricsLoader（FUNC-LYRICS）

> 依据：`WatchLyricsLoader.swift`（纯函数 parse/decode/load）。全部由 WatchLyricsLoaderTests 覆盖，此处为回归锚点。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-LYRICS-001 | P0 | 同目录同名 .lrc 优先加载 | 音频 `A.mp3` 与同目录 `A.lrc` 同时存在 | `WatchLyricsLoader.load(for:)` | 命中同目录文件，解析返回非空数组 | 自动化（testLoadSameDirectoryHit） |
| FUNC-LYRICS-002 | P1 | Downloads/Other 兜底查找 | 音频在 Downloads/Audio，歌词被归档到 Downloads/Other | load | 命中 Other 目录的同名 .lrc | 自动化（待补） |
| FUNC-LYRICS-003 | P1 | 扩展名大小写兼容 | 仅存在 `A.LRC`（大写） | load | 正常命中解析 | 自动化（testLoadUppercaseLRCExtension） |
| FUNC-LYRICS-004 | P0 | UTF-8 / GB18030 双编码 | 同内容 .lrc 分别以 UTF-8 与 GB18030 保存 | load 两次 | 均解析成功，中文不乱码 | 自动化（testLoadUTF8Encoding / testLoadGB18030Encoding） |
| FUNC-LYRICS-005 | P1 | 多时间戳展开 + 排序 | 一行含 `[00:10.00][00:20.00]相同文本`，且行序乱序 | parse | 展开为 2 行（time=10/20，同文本）；整体按 time 升序 | 自动化（testParseMultiTimestampExpansion / testParseSortedByTime / testParseTimestampPrecisions） |
| FUNC-LYRICS-006 | P1 | offset 平移与负值钳制 | 含 `[offset:+500]` 与 `[offset:-99999]` 两种文件 | parse | +500ms 全部行 +0.5s；负 offset 使 time<0 的行钳制到 0 | 自动化（testParsePositiveOffset / testParseNegativeOffsetClampToZero） |
| FUNC-LYRICS-007 | P0 | 元数据/空行忽略与空结果 | 含 `[ti:]`/`[ar:]` 行、纯时间戳无文本行；以及无 .lrc 的音频 | parse / load | 元数据行与空文本行被丢弃；无文件或解析为空 → 返回 []，UI 不显示歌词入口 | 自动化（testParseMetadataLinesIgnored / testParseEmptyTextLineDropped / testParseNoTagsReturnsEmpty / testLoadNoLyricsReturnsEmpty） |

### 2.4 专辑封面 WatchArtworkLoader（FUNC-ARTWORK）

> 依据：`WatchArtworkLoader.swift`（flac → 手动解析 METADATA_BLOCK_PICTURE；其余 → AVAsset commonMetadata；normalized 归一化 ≤240px RGB）。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-ARTWORK-001 | P1 | FLAC PICTURE block 提取 | 含内嵌封面的 flac | 播放该文件 | 唱片中心显示封面；Now Playing 锁屏封面同步 | 模拟器手动 |
| FUNC-ARTWORK-002 | P1 | 无封面/非 fLaC magic 返回 nil | 无封面 flac；伪造 fLaC 头但无 type=6 block 的文件 | 调用 load | 返回 nil；UI 回落品牌橙类型图标，不崩溃 | 自动化（待补） |
| FUNC-ARTWORK-003 | P1 | 截断 FLAC 元数据防护 | block 声明长度超出文件实际大小的畸形 flac | 调用 load | `offset + length <= data.count` 守卫生效，返回 nil，不越界崩溃 | 自动化（待补） |
| FUNC-ARTWORK-004 | P1 | mp3/m4a AVAsset 封面提取 | 含 ID3 APIC 的 mp3、含 covr 的 m4a | 播放 | 封面经 `load(.dataValue)` 提取成功显示 | 模拟器手动 |
| FUNC-ARTWORK-005 | P2 | ogg/wma/ape 无封面回落 | 播放 ogg | load 返回 nil，唱片显示类型图标 | 模拟器手动 |
| FUNC-ARTWORK-006 | P0 | 【回归】封面归一化防 Now Playing 异常 | 内嵌 HEIC 或超大（>1000px）封面的音频 | 真机播放后退到表盘，看 Now Playing | normalized 输出 ≤240px 标准 RGB 位图；Now Playing 注册正常，后台音频不被系统挂起（旧 bug：HEIC/CMYK 导致 findWriterForTypeAndAlternateType 报错、后台失声） | 真机待人工 |
| FUNC-ARTWORK-007 | P1 | 快速切歌封面不串台 | 两个封面不同的音频文件 | 播放页快速 ⏭ 切歌 | 旧任务的异步封面结果因 `currentFile?.id` 校验被丢弃，封面始终属于当前曲 | 模拟器手动 |

### 2.5 下载管线 WatchFileDownloadManager（FUNC-DL）

> 依据：`WatchFileDownloadManager.swift`（maxConcurrent=3、防重、didFinishDownloadingTo 五步走：大小校验 → magic 校验 → manifest → 归档 → 回调）、`vistaplayer-server.py`（/api/files JSON）。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-DL-001 | P0 | 单文件下载完整落盘 | Mac Server 运行，设置页已配置 IP/端口 | 下载页扫描 → 点击一个 mp3 | 任务 queued→downloading→completed；文件落 Downloads 根后归档 Audio；manifest 写入 expectedBytes/actualBytes/etag/quickFingerprint；onTaskCompleted 触发本地列表刷新 | 模拟器手动 |
| FUNC-DL-002 | P0 | 同名任务防重 | 文件 X 下载中 | 再次点击 X | 复用既有任务（`state.isActive`），tasks 数不增加 | 模拟器手动 |
| FUNC-DL-003 | P1 | 并发上限 3 与补位 | 远端 ≥5 个文件 | 一键下载全部 | 同时 downloading ≤3；一个完成后队列自动补位一个，直至清空 | 模拟器手动 |
| FUNC-DL-004 | P1 | 进度回调推进 | 下载较大文件（>50MB） | 观察任务行 | didWriteData 回调驱动 progress 0→1，字节数实时更新 | 模拟器手动 |
| FUNC-DL-005 | P2 | 未知大小（chunked）不定态 | 用不返回 Content-Length 的服务（如对端 chunked 代理） | 下载 | progress=-1，UI 显示不定态进度条；完成后 expectedBytes=-1，跳过大小强校验 | 模拟器手动 |
| FUNC-DL-006 | P0 | Content-Length 不一致判失败 | 对端截断响应（可用 Charles 断点或中途 kill server） | 下载 | actual≠expected → 任务 failed（code 1001，文案含期望/实际字节数）；文件保留在 Downloads 供排查；manifest 已记录 | 自动化（大小判定逻辑：testVerifySizeMismatchIsCorrupted）+ 模拟器手动 |
| FUNC-DL-007 | P0 | magic 校验失败判失败 | 服务器上放「HTML 改名 .mp3」 | 下载 | 容器头校验不过 → failed（code 1002「容器校验失败」）；不进入媒体库播放流程 | 自动化（testContainerMagicHTMLMasqueradingAsMP3Fails）+ 模拟器手动 |
| FUNC-DL-008 | P1 | 文件名百分号解码 | 远端文件名含空格/中文（URL 编码 %20/%E4...） | 下载 | 落盘文件名 `removingPercentEncoding` 解码正确（如 `All I Have.flac`），不出现 %20 | 模拟器手动 |
| FUNC-DL-009 | P1 | 同名落盘覆盖 | 本地 Downloads 已有同名文件 | 重新下载同名文件 | 先 removeItem 再 moveItem，不残留旧内容、不报错 | 模拟器手动 |
| FUNC-DL-010 | P0 | 归档后 manifest 跨目录迁移 | 正常下载一个 mp3 | 检查 Downloads/Audio/.vistaplayer_manifest.json | 条目从 Downloads 根 manifest 移到 Audio manifest，fileName 同步（重名加序号时也正确） | 模拟器手动 |
| FUNC-DL-011 | P1 | 取消任务 | 大文件下载中 | cancel(task) / cancelAll() | 任务从列表移除；activeTasks 回收；后续任务正常补位 | 模拟器手动 |
| FUNC-DL-012 | P2 | downloadBatch 批量入队 | serverURL + 相对路径数组 | 调用 downloadBatch | 每个路径拼成绝对 URL（`URL(string: path, relativeTo:)`）逐个入队；非法路径跳过 | 模拟器手动 |
| FUNC-DL-013 | P1 | /api/files 两种 JSON 格式兼容 | ① vistaplayer-server.py（`{"path","items"}` 包装）；② 自建直接返回数组的服务 | 分别扫描 | 两种格式均解析出文件列表，目录项被过滤 | 模拟器手动 |
| FUNC-DL-014 | P1 | 裸 http.server HTML fallback 解析 | `python3 -m http.server` 作为对端 | 扫描 | /api/files 404 → fallback 解析 HTML 目录列表 `<a href>`，过滤 Parent Directory/query/绝对路径项，识别目录尾部 `/` | 模拟器手动 |

### 2.6 存储 WatchStorageManager（FUNC-STORAGE）

> 依据：`WatchStorageManager.swift`（Documents/{Played,Tmp,Downloads/{Audio,Video,Other}}、归档、配额/LRU、重命名、删除）。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-STORAGE-001 | P0 | 下载归档扩展名映射 | 下载 mp4、mkv、mp3、flac、mka、.lrc、.txt 各一 | 等待完成 | 视频系（含 mkv/avi/ts 等）→ Video；音频系（含 flac/ogg/opus/wma/ape/mka）→ Audio；其余（lrc/txt）→ Other | 自动化（WatchStorageManagerTests 部分）+ 模拟器手动 |
| FUNC-STORAGE-002 | P0 | .unknown 文件不进媒体列表 | Downloads/Other 有 .lrc 歌词 | 调 listFiles() | `mediaType == .unknown` 被过滤，.lrc 不出现在媒体库/播放列表/首页 | 自动化（WatchStorageManagerTests） |
| FUNC-STORAGE-003 | P1 | 归档重名加序号 | Downloads/Audio 已有 `A.mp3`，Downloads 根又下载一个 `A.mp3` | 触发 organize | 新文件落为 `A (1).mp3`，两个文件共存 | 模拟器手动 |
| FUNC-STORAGE-004 | P0 | listFiles 扫描范围与排序 | Played/Downloads/Audio/Video/Other 各放文件，含一个子目录 | 调 listFiles() | 五个目录文件全部列出；子目录本身跳过；按 mtime 倒序 | 自动化（WatchStorageManagerTests） |
| FUNC-STORAGE-005 | P1 | 配额检查 needsCleanup / currentUsage | 已知大小文件若干 | 调 currentUsage / needsCleanup(quota) | 用量 = Played+Downloads 递归内文件字节和；超过配额返回 true | 自动化（待补） |
| FUNC-STORAGE-006 | P2 | LRU 清理 cleanupTo | 文件 mtime 各不相同，总用量超配额 | 调 cleanupTo(quotaBytes) | 从最旧开始逐个删除直到 ≤ 配额。注：当前版本无自动触发入口（设置页「播放后自动清理」开关尚无消费方），本条验证函数行为本身 | 自动化（待补） |
| FUNC-STORAGE-007 | P0 | 重命名字符清洗 | 文件 `A.mp3` | renameFile 传入 `  新/名:字  ` | 清洗为 `新-名-字.mp3`（去首尾空白、`/`与`:`→`-`）；扩展名保持不变 | 模拟器手动 |
| FUNC-STORAGE-008 | P0 | 重命名边界 | 文件 `A.mp3`，同目录已有 `B.mp3` | ① 传空串/纯空白；② 传 `B`；③ 传 `A`（同名） | ① 返回 nil（上层 toast「重命名失败」）；② 返回 nil（冲突）；③ 返回原 URL，无操作不碰历史 | 模拟器手动 |
| FUNC-STORAGE-009 | P0 | 删除联动清理 | 文件有 manifest 条目 + 历史记录 | appModel.delete(file) | 文件删除；manifest 条目移除；history 条目移除；本地列表/首页/队列同步刷新 | 模拟器手动 |
| FUNC-STORAGE-010 | P1 | 清空缓存 deleteTmpFiles | Documents/Tmp 有残留临时文件 | 设置页「清空缓存」确认 | Tmp 目录清空；正式文件不受影响；列表刷新 | 模拟器手动 |

### 2.7 历史与断点 WatchHistoryStore（FUNC-HISTORY）

> 依据：`WatchHistoryStore.swift`（JSON 持久化、maxEntries=100）、`WatchPlayerView.startPlayback`（断点钳制）、`saveFinalPosition`（ended 防回写）、`WatchAppModel.rename`（迁移）。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-HISTORY-001 | P0 | record 新条目置顶 / 已有条目 upsert | 空历史 | record(A)；record(B)；再 record(A) | A 插入首位；B 再插后 A 在次位；再 record(A) 原位更新不重复 | 自动化（testRecordInsertsNewEntryAtFront / testRecordUpsertsExistingEntry） |
| FUNC-HISTORY-002 | P1 | 100 条上限 | 连续 record 105 个不同文件 | 检查 entries | 只保留最新 100 条 | 自动化（testMaxEntriesLimit） |
| FUNC-HISTORY-003 | P1 | updatePosition 对无条目静默跳过 | 空历史 | updatePosition(不存在 id) | 无崩溃、不创建条目（新条目必须走 record） | 自动化（testUpdatePositionNonexistentIsNoOp） |
| FUNC-HISTORY-004 | P0 | 持久化与重启恢复 | 有若干历史 | 杀进程重启 App | History.json 读回，按 lastPlayedAt 倒序；损坏的 JSON 不崩溃（视为空历史） | 自动化（testPersistenceRoundtrip）+ 模拟器手动（重启） |
| FUNC-HISTORY-005 | P0 | 起播即登记历史 | 从未播过的文件 | 点击进入播放页后立即返回（播放 <5s） | history 已有该文件条目（record 在 open 前调用），首页出现「继续播放」 | 模拟器手动 |
| FUNC-HISTORY-006 | P0 | 【连播防护②】结尾断点钳制 | 历史 position ≥ duration-5s（或 ≥95%） | 再次点播该文件 | resumePos 钳制为 0，从头播放；不触发「起播即 ended」 | 模拟器手动 |
| FUNC-HISTORY-007 | P0 | ended 断点防回写 | 音频自然播完（.ended） | 检查 history 条目 | saveFinalPosition 因 `state == .ended` 跳过；配合 PLAYLIST-011 的清零，断点保持 0，不会被 onDisappear/5s 轮询写回结尾 | 模拟器手动 |
| FUNC-HISTORY-008 | P0 | 重命名后历史迁移 | 文件有断点后重命名 | 完成重命名 | id（SHA256 路径+大小+mtime）变化后，断点/时长/时间迁移到新 id，旧 id 条目删除；首页「继续播放」指向新文件 | 模拟器手动 |

### 2.8 设置与本地化 WatchAppSettings / WatchLocalization / WatchAppLanguage（FUNC-SET）

> 依据：`WatchAppSettings.swift`、`WatchLocalization.swift`（isa 交换 + L()）、`WatchAppLanguage.swift`（50 语言 + RTL）。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| FUNC-SET-001 | P0 | 首次启动默认值 | 全新安装（清 UserDefaults） | 启动 | host=""、port=8000、autoCleanup=false、quota=1.0GB、defaultRate=1.0、backgroundAudio=true、shuffle=false、loopMode=.all、language=.system | 自动化（testDefaultValues） |
| FUNC-SET-002 | P0 | macServerURL 拼合 | host 为空 / 填入 `192.168.1.126` | 读 macServerURL | 空 → nil；填入 → `http://192.168.1.126:8000` | 自动化（testMacServerURLComposition） |
| FUNC-SET-003 | P1 | 端口输入过滤 | 设置页端口输入框 | 输入字母/符号、`0`、`99999` | 非数字被过滤；仅 1...65535 写入生效；URL 预览同步 | 模拟器手动 |
| FUNC-SET-004 | P0 | 默认倍速持久化与起播应用 | 设默认倍速 1.5 | 重启 App → 播放任一 AVPlayer 路由文件 | 起播后 rate=1.5；播放页倍速胶囊显示 1.5x；胶囊切档写回 defaultPlaybackRate | 自动化（testPlaybackRatePersistenceRoundTrip）+ 模拟器手动 |
| FUNC-SET-005 | P0 | 后台音频开关联动音频会话 | 后台音频开 → 关 | 切换开关 | 关闭时 `audioSession.deactivate()` 立即停用会话（后台播放随之停止）；开启时 activateBackgroundAudio | 自动化（持久化：testBackgroundAudioEnabledPersistenceRoundTrip）+ 真机待人工（会话行为） |
| FUNC-SET-006 | P1 | shuffle/loopMode 持久化 | 改随机开、单曲循环 | 重启 App | 设置恢复；切歌行为按恢复值 | 自动化（testShuffleAndLoopModePersistence） |
| FUNC-SET-007 | P0 | 界面语言即时切换 | 设置 → 通用 → 语言 | 切换到 English | `WatchLocalization.apply` 重定向查表 + `.id(appLanguage)` 整树重建，全部 L() 文案立即变英文，无需重启；AppleLanguages 同步写入（下次启动系统层生效） | 自动化（testAppLanguagePersistenceAndAppleLanguagesSync）+ 模拟器手动 |
| FUNC-SET-008 | P1 | 源语言 zh-Hans 直通 / 跟随系统回落 | 语言=简体中文 / 跟随系统 | 观察文案 | zh-Hans 走 key 直通（key 即中文）；.system 清除重定向回落系统解析 | 模拟器手动 |
| FUNC-SET-009 | P1 | 目标语言缺词条回落 | 切到某小语种（如 odia） | 浏览各页 | 缺失词条经 `optionalLocalizedString` 返回 nil → 回落主 Bundle（en-US 链），不出现 raw key 裸露占位异常 | 模拟器手动 |
| FUNC-SET-010 | P0 | RTL 语言布局方向 | 依次切 ar / he / ur | 观察首页/设置/播放页 | `layoutDirection=.rightToLeft`，整树镜像；切回中文恢复 LTR | 模拟器手动 |

---

## 3. UI 测试用例

### 3.1 播放页 WatchPlayerView / WatchQueueView / WatchLyricsView / WatchVolumeView（UI-PLAYER）

> 依据：`WatchPlayerView.swift`（5 图标控制栏、倍速胶囊、进度条拖动、表冠 seek、视频全屏层、歌词层）、`WatchQueueView.swift`、`WatchLyricsView.swift`、`WatchVolumeView.swift`。模拟器手势注入不可信，全部手动。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| UI-PLAYER-001 | P0 | 播放页布局完整性 | 播放任一音频 | 进入播放页 | 顶栏左上返回/右上队列+倍速胶囊；舞台唱片；曲名卡（去扩展名标题 + `EXT · 大小` 副标题）；控制栏 5 图标顺序 = 音量/⏮/▶大白圆/⏭/播放模式；模式小字常驻（「列表循环/随机播放/单曲循环」）；进度条左正右负时间（`MM:SS` / `-MM:SS`） | 模拟器手动 |
| UI-PLAYER-002 | P0 | 播放/暂停图标与状态联动 | 播放中 | 点大白圆两次 | 图标 play.fill⇄pause.fill 即时切换（player 直接 @EnvironmentObject 注入，不滞后） | 模拟器手动 |
| UI-PLAYER-003 | P0 | 倍速胶囊单击循环切档 | AVPlayer 路由播放中 | 连续单击倍速胶囊 6 次 | 依次 1.0→1.25→1.5→2.0→0.5→0.75→（回到 1.0）；每次瞬时 toast 显示新档位（约 0.8s 消失）；写回 `defaultPlaybackRate` 持久化 | 模拟器手动 |
| UI-PLAYER-004 | P1 | 倍速长按弹完整档位 | AVPlayer 路由播放中 | 长按胶囊 ≥0.5s | 弹 confirmationDialog：0.5/0.75/1.0/1.25/1.5/2.0 + 取消，message 显示当前倍速；选择即生效并持久化 | 模拟器手动 |
| UI-PLAYER-005 | P0 | FLAC 路由倍速锁定提示 | FLAC 路由播放中 | 单击/长按倍速胶囊 | 不切档；toast「该格式倍速固定 1.0x」+ failure 触觉；`playbackRate` 不变 | 模拟器手动 |
| UI-PLAYER-006 | P0 | 进度条拖动 seek | 播放中 | 按住进度条左右拖动后松手 | 拖动中左时间实时预览目标位置；松手 seek 到对应位置；拖到两端钳制 0/duration；有 click 触觉 | 模拟器手动 |
| UI-PLAYER-007 | P1 | duration=0 时拖动安全 | 文件刚打开 duration 尚未加载 | 立即拖动进度条 | guard 生效，不响应不崩溃，无除零 | 模拟器手动 |
| UI-PLAYER-008 | P0 | 数字表冠 seek | 播放中 | 转动表冠 | 每 3 单位 = ±1s seek；全屏中转动时亮出控制层并重置 3s 隐藏计时 | 真机待人工（表冠手感/步进） |
| UI-PLAYER-009 | P0 | 视频全屏进出不中断 | 播放视频 | 单击舞台或右下角全屏按钮进入全屏 → ✕ 退出 | 同一 AVPlayer 实例，画面/声音不中断；全屏层含左上 ✕、中央播放暂停、底部进度条 | 模拟器手动 |
| UI-PLAYER-010 | P1 | 全屏控制层 3s 自动隐藏 | 视频全屏中 | 进入后静置 3s → 单击画面 → 再静置 | 3s 后控制层淡出；单击重新显示并重置计时；再 3s 又隐藏 | 模拟器手动 |
| UI-PLAYER-011 | P0 | 歌词层进出与跟随 | 音频有同名 .lrc / 无 .lrc 各一 | ① 有歌词：单击唱片进入歌词层，单击画面或左上 ✕ 退出；② 无歌词：单击唱片 | ① 进入全屏歌词，当前行居中高亮（白 semibold），随 position 滚动，首行/末行可滚到中央；退出回唱片；② 无任何反应；切歌后歌词层自动退出 | 模拟器手动 |
| UI-PLAYER-012 | P0 | 状态 toast 与返回按钮 | 慢速起播/损坏文件 | ① 起播瞬间观察；② 播放损坏文件；③ 点左上返回 | ① loading/buffering 显示「加载中…」中央 toast；② error 显示错误文案 toast；③ dismiss 回上一页；**页面上没有 watchOS 26 系统圆形 ✕**（已被 NavigationStack+toolbar hidden 去除），自绘返回键可用 | 模拟器手动 |
| UI-PLAYER-013 | P1 | 队列面板功能 | 播放中，队列 ≥3 | 右上队列按钮 → 面板内：±15s、随机、循环、点击其他行跳播、点击当前行 | 工具行 4 按钮生效（seek ±15s、shuffle toggle、loop off→all→one 循环）；当前行品牌橙高亮；点其他行跳播；点当前行无操作；损坏行红色且点击不跳播；头部显示「N 首 · 过滤名」 | 模拟器手动 |
| UI-PLAYER-014 | P1 | 音量面板表冠精调 | 播放中 | 点 🔊 → 转表冠 → 完成 | 面板 1% 步进（by:0.01）带步进触觉；百分比/胶囊条/扬声器图标档位联动；`player.volume` 双路由生效；外部音量变化回同步表冠位置 | 真机待人工（触觉）+ 模拟器手动（数值联动） |

### 3.2 首页 WatchHomeView（UI-HOME）

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| UI-HOME-001 | P0 | 「继续播放」Hero 卡 | 有 ≥1 条断点历史 | 打开首页 | Hero 卡显示最近断点文件：封面符号、文件名、`已用/总长 · EXT`、细进度条；caption=「继续播放」 | 模拟器手动 |
| UI-HOME-002 | P0 | 正在播放优先 + 实时进度 | 后台音频播放中回首页 | 观察 Hero 卡 | 正在播放的文件优先成为 Hero；caption=「正在播放」（带波形动画）/「已暂停」；进度随 player.position 每 0.5s 实时刷新 | 模拟器手动 |
| UI-HOME-003 | P1 | 空态 | 全新安装无历史 | 打开首页 | 显示「暂无播放记录」+ 引导文案，不显示 Hero | 模拟器手动 |
| UI-HOME-004 | P0 | 最近播放滑动删除 | ≥2 条历史 | 左滑一行 → 删除 | 文件从磁盘删除、历史清除、列表刷新（`appModel.delete` 全联动） | 模拟器手动 |
| UI-HOME-005 | P0 | 损坏文件点击弹详情 | 有 corrupted 文件（见 ERR-003 制造） | 点击该行/Hero | 不起播，弹 alert 显示大小/类型/断点/完整性与原因 | 模拟器手动 |
| UI-HOME-006 | P1 | 刷新按钮与已删文件剔除 | 用调试手段删除沙盒文件但保留历史 | 点品牌行刷新按钮 | localFiles 重扫；历史里指向已不存在文件的条目不出现在首页（recentItems 只保留磁盘存在者） | 模拟器手动 |

### 3.3 媒体库 WatchLibraryView（UI-LIBRARY）

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| UI-LIBRARY-001 | P0 | 类型过滤胶囊 | 库内音频+视频混合 | 「全部」页点 全部/音频/视频 胶囊 | 列表即时过滤；胶囊选中态品牌橙；数量行同步 | 模拟器手动 |
| UI-LIBRARY-002 | P0 | 搜索过滤 | 文件名含「夜」「Night」 | 搜索框输入 | 大小写不敏感匹配；清空恢复全量 | 模拟器手动 |
| UI-LIBRARY-003 | P1 | 排序切换 | ≥3 个不同大小/日期文件 | 排序按钮 → 名称/日期/大小 | 列表按 名称 localizedStandardCompare / 日期倒序 / 大小倒序 重排；当前选项带「（当前）」 | 模拟器手动 |
| UI-LIBRARY-004 | P0 | 滑动三操作 | 任一文件 | 左滑 → 删除/重命名/信息 | 删除先弹确认 alert（确认后才执行）；重命名弹 sheet（空名禁用保存、提示扩展名不变）；信息弹详情 alert（完好文件含「立即播放」，损坏文件含「删除文件」） | 模拟器手动 |
| UI-LIBRARY-005 | P0 | 损坏文件标识与阻断 | 有 corrupted 文件 | 观察列表并点击 | 文件名/图标红色；点击弹详情而非起播 | 模拟器手动 |
| UI-LIBRARY-006 | P1 | 当前播放高亮与断点百分比 | 播放中返回媒体库 | 观察列表 | 当前行行尾 speaker.wave.2 图标 + 品牌橙标题；有断点的文件副标题带 `· N%` | 模拟器手动 |

### 3.4 下载页 WatchDownloadListView（UI-DOWNLOAD）

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| UI-DOWNLOAD-001 | P0 | 未配置服务器提示 | host 为空 | 打开下载页 | 显示「未配置 / 去设置页输入 Mac Server 地址」；扫描按钮无效 | 模拟器手动 |
| UI-DOWNLOAD-002 | P0 | 扫描远端文件列表 | Mac Server 运行且已配置 | 点扫描 | 「扫描中...」→ 列出文件（目录被过滤）；空目录显示「Mac Server 上没有可播放的媒体文件」；失败显示「连接失败：…」 | 模拟器手动 |
| UI-DOWNLOAD-003 | P0 | 远端行三态防重复 | 远端有 未下载/下载中/已下载 三种文件 | 逐行点击 | 未下载→点击入队；下载中→置灰不响应；已下载→绿色「已下载」不响应 | 模拟器手动 |
| UI-DOWNLOAD-004 | P1 | 一键下载全部 | 远端 5 个未下载文件 | 点「下载全部音视频（5 个）」 | 全部入队（3 并发+排队）；按钮变「全部已下载」；重复点击不重复入队 | 模拟器手动 |
| UI-DOWNLOAD-005 | P0 | 下载任务行状态显示 | 大文件下载中 + 一个失败任务 | 观察下载任务区 | 下载中：进度条+字节数+百分比；完成：绿勾「下载完成」；失败：红叹号+错误文案 | 模拟器手动 |

### 3.5 设置页 WatchSettingsView / WatchLanguageView（UI-SETTINGS）

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| UI-SETTINGS-001 | P0 | Mac Server 配置区 | 无 | 输入 IP 与端口 | URL 预览实时拼合；非法端口不写入（见 FUNC-SET-003）；页脚提示启动命令 | 模拟器手动 |
| UI-SETTINGS-002 | P1 | 存储行与清空缓存 | 已有下载文件 | 观察存储行 → 点「清空缓存」确认 | 显示 已用/配额（500MB/1GB/2GB 可选）；进度条随用量；清空后 Tmp 清空 | 模拟器手动 |
| UI-SETTINGS-003 | P0 | 语言入口与列表 | 无 | 通用 → 语言 | 入口右侧显示当前语言 displayName；列表 = 跟随系统 + 50 种语言，均以母语自称显示；当前项打勾；选择后返回且全 App 即时切换 | 模拟器手动 |
| UI-SETTINGS-004 | P2 | 关于区版本号 | 无 | 滑到底部 | 显示 CFBundleShortVersionString（缺省 1.0） | 模拟器手动 |

---

## 4. 端到端测试用例（E2E）

> 跨模块完整用户流程，发布前全量执行。除标注外均模拟器 + Mac Server 可跑。

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| E2E-001 | P0 | 完整链路：下载 → 播放 → 断点续播 | Mac Server 含 mp3+mp4；全新安装 | 设置 IP/端口 → 下载页扫描 → 下载 1 mp3 + 1 mp4 → 媒体库点 mp3 播 30s 退出 → 首页「继续播放」点回 | 下载完成自动归档 Audio/Video 并进列表；起播正常；退出后首页 Hero 显示 30s 断点；再进从 30s 续播 | 模拟器手动 |
| E2E-002 | P0 | 音频后台连播全链 | 后台音频开；≥3 个短音频 | 点播第 1 个 → 退出播放页 → 等自然播完 → 观察 Now Playing | 退出后继续出声；播完自动换第 2 首（不弹 UI）；锁屏/Now Playing 标题与封面随曲目切换；⏮⏭ 命令可用 | 真机待人工 |
| E2E-003 | P0 | 列表循环环绕整库不中断 | loop.all；3 个短音频 | 点播第 1 个，静置等连播 | 依次 1→2→3→1 环绕；每个自然播完的文件断点被清零，环绕回来从头播；无「秒切连锁跳过」 | 模拟器手动 |
| E2E-004 | P0 | 损坏文件端到端拦截 | Mac Server 放「HTML 改名 .mp3」 | 下载该文件 → 媒体库查看 → 点击 | 下载任务 failed（容器校验失败）；若文件残留进列表则红名显示「损坏」，点击弹详情 alert 且阻断起播；App 层 play() 同样拒绝并 toast「文件已损坏」 | 模拟器手动 |
| E2E-005 | P1 | 重命名不断档 | mp3 已播 30s 有断点 | 媒体库重命名 → 回首页点「继续播放」 | 历史迁移到新 id；从新断点续播；队列定位正常 | 模拟器手动 |
| E2E-006 | P1 | 歌词端到端 | Mac Server 含 `song.mp3` + 同名 `song.lrc` | 两个都下载 → 播放 mp3 → 单击唱片 | .lrc 归档 Other 后仍被兜底命中；唱片单击进全屏歌词；当前行随播放滚动高亮；单击退出 | 模拟器手动 |
| E2E-007 | P1 | 多语言主链路走查 | 无 | 切 English → 跑 E2E-001 主链路 → 切 العربية 看 RTL → 切回跟随系统 | 全流程英文文案无 raw key；阿语布局镜像正确；切回正常 | 模拟器手动 |

---

## 5. 异常与边界测试用例（ERR）

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| ERR-001 | P0 | 服务器不可达 | 配置错误 IP / 关掉 Mac Server | 下载页扫描 | URLSession 超时（60s）或立即失败；显示「连接失败：…」；App 不崩溃、扫描态复位 | 模拟器手动 |
| ERR-002 | P0 | 下载中途断网 | 大文件下载中 | 关闭 Mac Wi-Fi / kill server | 任务 didCompleteWithError → failed；isDownloading 复位；恢复网络后可重新下载同名文件（无僵尸任务占用防重） | 模拟器手动 |
| ERR-003 | P0 | 0 字节与伪容器文件 | 服务器放 0 字节 .mp3、文本改名 .flac | 下载 | 0 字节 →「文件大小为 0」；伪 FLAC →「缺少 fLaC 头」；均 failed 不入库 | 自动化（testContainerMagicZeroByteFileFails 等）+ 模拟器手动 |
| ERR-004 | P1 | 播放已被外部删除的文件 | 历史存在但磁盘文件已删 | 从首页点击该条 | 首页已剔除该条目（UI-HOME-006）；若经媒体库残留入口进入，open 失败 → error toast，不崩溃 | 模拟器手动 |
| ERR-005 | P1 | wma/ape 实际解码失败 | wma 文件（AVAudioFile 不支持） | 点击播放 | FLACAudioPlayer open 抛错 → `state=.error` + 「无法解码（FLAC fallback）」toast；不崩溃、不留半初始化 engine | 模拟器手动 |

---

## 6. 非功能测试用例（NF）

| 编号 | 优先级 | 标题 | 前置条件 | 步骤 | 预期结果 | 执行方式 |
|---|---|---|---|---|---|---|
| NF-001 | P1 | 起播耗时基线 | Release 构建；本地 mp3 / flac / mp4 各一 | 点击文件 → 出声/出画面计时，各测 5 次取中位数 | 记录基线（参考：mp3 ≤1.5s、flac ≤2s、mp4 ≤2.5s，模拟器值仅供趋势对比）；回归版本不得劣化 >30% | 模拟器手动 |
| NF-002 | P1 | 切歌耗时 | 播放页前台，队列 ≥5 | 连点 ⏭ 10 次 | 每次换曲 ≤1s 感知完成（sheet 重建 + 起播）；无卡死、无错位（封面/歌词/曲名与声音一致） | 模拟器手动 |
| NF-003 | P1 | FLAC 长时播放内存稳定 | ≥30min 的 flac | Instruments Allocations 挂真机连续播放 30min | 内存平台期稳定（分块调度 chunk 11025 × inFlight 3，不应随播放时长增长）；无泄漏 | 真机待人工 |
| NF-004 | P0 | 后台音频保活 | 后台音频开；播放长音频 | 退出播放页 → 锁屏/垂腕 30min | 全程不断流；Now Playing 始终登记本 App；回播放页直接接管不重开（`startPlayback` 同 id 判断） | 真机待人工 |
| NF-005 | P0 | 中断与路由恢复 | 真机 + 蓝牙耳机 | ① 播放中来闹钟/来电 → 挂断；② 播放中断开蓝牙 → 重连 | ① interruptionBegan 自动暂停；ended 且 shouldResume 时自动恢复；② oldDeviceUnavailable → 自动暂停（不继续外放/静默走流） | 真机待人工 |

---

## 7. 附录

### 7.1 优先级语义与发布门禁

- **P0**（发布前必须 100% 通过）：播放双路由、断点/连播防护三件套、下载校验拦截、删除/重命名联动、语言切换、后台音频保活。
- **P1**（重要功能）：封面、歌词、排序/搜索、队列面板、性能基线。
- **P2**（边界/锦上添花）：chunked 未知大小、版本号显示等。

### 7.2 测试数据准备清单

| 类别 | 内容 |
|---|---|
| 视频 | 正常 mp4（H.264）、mov、3gp、截断 mp4（损坏样本） |
| 原生音频 | mp3（含 ID3 封面 / 无封面）、m4a（含 covr）、aac、wav、m4b |
| fallback 音频 | flac（含 PICTURE 封面 / 无封面 / 44.1k / 96k 采样率）、ogg、opus、wma（预期解码失败样本）、ape |
| 歌词 | 同名 .lrc：UTF-8、GB18030、多时间戳行、含 [offset:]、大写 .LRC 各一 |
| 异常文件 | 0 字节 .mp3、HTML 改名 .mp3/.flac、文本改名 .mkv、中文/空格/特殊字符文件名 |
| 服务器 | `scripts/vistaplayer-server.py`（JSON API 路径）+ `python3 -m http.server`（HTML fallback 路径） |

### 7.3 已知行为备注（不算缺陷，测试时不要误报）

- 设置页「播放后自动清理」开关可切换并持久化，但当前版本**无消费方**（不会真的自动删除已播文件）；`cleanupTo` LRU 已实现但无自动触发入口。
- `.m4b` 在 `WatchMediaFile.fromFile` 中归类为 video，在播放核心里按音频路由 —— 播放页会挂 VideoPlayer 而非唱片，属已知不一致。
- `.oga` 扩展名在媒体类型判定中落入 unknown（会被列表过滤），但播放核心路由表包含它 —— 经 Other 归档的 .oga 文件不会出现在媒体库。
- FLAC fallback 路由 `setRate` 只保存值不改变实际速度（watchOS 无 AVAudioUnitTimePitch），UI 已用 `isRateLocked` 锁定提示。
- watchOS 26 的 `fullScreenCover` 系统圆形 ✕ 为平台行为，已被 `NavigationStack + toolbar(.hidden)` 去除；**不要**针对系统按钮写用例，只验证自绘返回按钮。
- 模拟器上音频输出走 Mac 扬声器，音量/破音/保活结论一律以真机为准。
- 发布前一次性配置审查（非用例）：ATS 仅 `NSAllowsLocalNetworking` 放开局域网、后台模式仅 `audio`、`WKWatchOnly = YES`（见 `VistaPlayer.xcodeproj/project.pbxproj`），改动 Info.plist/工程配置时复查。
