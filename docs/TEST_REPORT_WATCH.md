# VistaPlayer for watchOS — 测试执行报告

> 日期：2026-08-31　环境：watchOS 26.5 模拟器（Apple Watch Ultra 3 49mm）+ macOS（Mac Server 冒烟）
> 用例库：`docs/TEST_PLAN_WATCH.md`（140 条）　自动化：`VistaPlayer Watch AppTests`（80 条）
> 执行边界：仅模拟器环境；真机专属项见 §6「待人工清单」

---

## 1. 执行摘要

| 维度 | 执行 | 结果 |
|---|---|---|
| 自动化单元/集成测试 | 80 / 80 通过（`xcodebuild test` 全绿） | ✅ |
| Mac Server API 冒烟 | 6 / 6 通过（修复后复测） | ✅ |
| 模拟器 UI 走查 | 关键流程 11 项，截图证据见 `docs/test-evidence/` | ✅（受限项见 §4） |
| 缺陷 | 发现 8 项，全部修复并复测通过 | ✅ |
| 遗留观察项 | 5 项（非阻断，见 §5） | 📋 |

## 2. 自动化测试明细（80/80 通过）

| 测试类 | 用例数 | 覆盖 |
|---|---|---|
| WatchLyricsLoaderTests | 13 | LRC 解析全矩阵（多时间戳/offset 正负/元数据丢弃/空行/排序/三种精度）、同目录命中、UTF-8/GB18030、无文件返回空 |
| WatchMediaFileTests | 10 | 扩展名分类（video/audio/fallback 组/unknown）、id 稳定性与区分度、大小写、formattedSize |
| WatchHistoryStoreTests | 9 | record 置顶/upsert 原位、entry 查询、updatePosition、remove、JSON 持久化往返、100 条上限 |
| WatchPlaylistStoreTests | 16 | 定位/推进/回退、loop 三态、shuffle 不重样、loop.off 越尾停尾部（修复后语义）、环绕、索引钳制 |
| WatchIntegrityCheckerTests | 13 | 伪 mp4/flac/ID3/MKV 正反例、HTML 冒充拦截、0 字节、未知扩展名放行、manifest 往返/迁移、fingerprint |
| WatchStorageManagerTests | 6 | 扩展名归档映射、归档移动+manifest 迁移、重名加序号、listFiles 过滤 .unknown（修复后语义） |
| FLACPositionTests | 4 | **进度速率回归（2x bug）、seek 后进度（飙结尾 bug）、暂停冻结、自然播完 ended** |
| WatchAppSettingsTests | 7 | 默认值、持久化往返、shuffle/loopMode 非法值回落、appLanguage + AppleLanguages 联动 |
| SanityTests | 2 | 测试基建自检 |

运行命令：
```bash
xcodebuild test -project VistaPlayer.xcodeproj -scheme "VistaPlayer Watch App" \
  -destination 'platform=watchOS Simulator,name=Apple Watch Ultra 3 (49mm)'
```

## 3. Mac Server 冒烟（scripts/vistaplayer-server.py）

| 用例 | 结果 |
|---|---|
| GET /api/server 返回 JSON 信息 | ✅ |
| GET /api/files 根目录 JSON 列表（中文/空格文件名、mediaType 正确分类） | ✅（修复后） |
| GET /api/files/<编码中文子目录> | ✅（修复后，此前未 unquote 必 404） |
| 静态 GET 中文名 .lrc | ✅ |
| 路径穿越 `/api/files/..`、`..%2F..%2Fetc`、`%2E%2E` | ✅ 全部 403/404 拦截（修复后） |
| 着陆页统计 | ✅ |

## 4. 模拟器 UI 走查（截图证据 docs/test-evidence/）

| 流程 | 证据 | 结果 |
|---|---|---|
| 首页空态 | 01-home.png | ✅ |
| 首页「继续播放」Hero（含断点 0:00/3:37 显示） | 03-home-hero.png | ✅ |
| 媒体库（103 文件、过滤胶囊、**歌词文件不再混入列表**） | 02-library.png | ✅ |
| FLAC 播放页（封面/控制栏/进度 00:02/-03:35 实时准确） | 08-player-callyoumine.png | ✅ |
| 歌词层（点唱片进入、当前行高亮居中、与 LRC 时间戳精确同步） | 09-lyrics.png / 12-lyrics-animals.png | ✅ |
| 歌词层退出回播放页 | 10-back-to-player.png | ✅ |
| 连播（shuffle 自然切歌 ×3，全程无人值守） | 10→11→12 序列 | ✅ |
| 后台音频（退出播放页回首页继续播，Hero 显示「正在播放」） | 10-back-to-player.png | ✅ |
| 重进接管不重开（Hero 点回正在播放的曲目，进度连续） | 11-player-blackmagic.png | ✅ |
| 设置页（Mac Server 配置持久化） | 05-settings.png | ✅ |
| 下载页空态/引导文案 | 06-download.png / 07-download-error.png | ✅ |

**走查限制说明**：本次会话中模拟器窗口被反复遮挡/移动（用户前台操作），合成点击（AX/cliclick）对部分「no-op Button + onTapGesture」控件不可驱动。以下用例未能自动化走查，标注为**模拟器手动**：视频全屏进出与控制层自动隐藏、暂停/播放按钮、倍速胶囊循环与长按档位、队列面板、音量面板、进度条拖动、表冠 seek、语言切换与 RTL。其中视频全屏、歌词进出、倍速、队列在本日早些时候的同代码人工/半自动走查中已见过正常表现（仅 NavigationStack 包装修复后未复验视频全屏，见 §6）。

## 5. 缺陷清单（已全部修复并复测）

| 编号 | 级别 | 模块 | 现象 | 根因 | 修复 |
|---|---|---|---|---|---|
| DEF-001 | P0 | FLACAudioPlayer | FLAC/OGG 等 fallback 格式进度约 2 倍速，歌词与演唱严重脱节 | `updatePosition()` 把 `renderedFrames`（chunk 完成累加）与 `playerNode.playerTime`（同一段音频）相加 | 重写为 renderedFrames + 墙钟插值（progressAnchorWall），回归用例 FUNC-CORE-001 |
| DEF-002 | P1 | FLACAudioPlayer | seek 后进度直接飙到结尾 | seek 前在飞 chunk 的 completion 回调污染新进度；playerTime 时间轴不可靠 | timelineGen 代数机制：旧代数回调整体忽略（进度/inFlight/EOF）；FUNC-CORE-002 |
| DEF-003 | P1 | WatchStorageManager | .lrc 歌词混进媒体库/播放列表，点击播放失败，连播可能误触秒切熔断 | `listFiles()` 不过滤 `.unknown` | 过滤 .unknown；FUNC-STORAGE-006 |
| DEF-004 | P2 | WatchPlaylistStore | loop.off 播完队尾后 currentIndex 被清空，下次 ⏭ 绕回队首、队列高亮丢失 | `nextIdx = nil` 被直接赋给 currentIndex | 越尾保持索引、返回 nil；FUNC-PLAYLIST-006/016 |
| DEF-005 | P1 | server 脚本 | /api/files 把 .mp3 等原生音频标为 `mediaType: "video"` | 分类集合混用 | 拆分 VIDEO/AUDIO/EXTENDED 四集合；curl 复测 ✅ |
| DEF-006 | P0 安全 | server 脚本 | /api/files 子目录接口可路径穿越（`/api/files/..` 可列出根目录外内容）；中文路径未 unquote | 未做解析+包含性校验 | unquote + resolve + 根目录包含性检查（403）；curl 复测 ✅ |
| DEF-007 | P2 | 测试基建 | 测试内 AVAudioFile 写 int16 WAV 在 ExtAudioFile 转换路径 SIGTRAP（watchOS 26.5 模拟器复现） | 平台转换路径缺陷 | 测试改为手写 RIFF 头 + PCM（已注释记录） |
| DEF-008 | P2 | 测试基建 | AppleLanguages 断言命中系统全局域，误报失败 | object(forKey:) 搜索全域 | 改查 persistentDomain（App 域） |

## 6. 遗留观察项（非阻断，建议后续处理）

| 编号 | 级别 | 说明 |
|---|---|---|
| F-001 | P2 | **无障碍**：大量控件用「no-op Button + onTapGesture」模式（播放页按钮、媒体库行、首页 Hero、过滤胶囊），VoiceOver/AX 激活触发的是空 action。建议把真实动作移入 Button action。改动有手势冲突历史（源码多处踩坑注释），需专项回归 |
| F-002 | P3 | 重复下载同名文件：Downloads 根目录覆盖 + 分类目录加序号，语义不一致，会产生「xxx (1).mp3」副本堆积 |
| F-003 | P3 | 下载页服务器 URL 折行显示不佳（`http://192.168.1.126:80\n00`） |
| F-004 | P3 | `m4b` 在 WatchMediaFile 归为 .video（应属音频/有声书），播放时按视频舞台处理无画面 |
| F-005 | P3 | 「自动清理」设置项当前无消费方（开关写了但无人读取），要么接上存储配额逻辑要么隐藏 |

## 7. 待人工清单（真机/手动）

| 用例编号 | 内容 | 要点 |
|---|---|---|
| FUNC-CORE-016 等 | 真机复核 FLAC 进度修复 | 真机音频会话激活时序与模拟器不同，抽测 FUNC-CORE-001~004 同场景 |
| FUNC-PLAYLIST-011/012、FUNC-HISTORY-006/007 | 连播防护三件套端到端 | 断点停在结尾 → 重进 → 不应连锁跳过 |
| NF-003/004 | 后台音频 30 分钟保活、锁屏/垂腕恢复、蓝牙路由切换 | 模拟器结论不可信 |
| UI-PLAYER-003/004/005 | 倍速胶囊单击/长按、FLAC 锁档 toast | 手势叠加，只能手动 |
| UI-PLAYER-视频全屏 | NavigationStack 包装修复后的视频全屏进出回归 | 本次未能自动走查到 |
| UI-SETTINGS-002/003 | 50 语言切换、RTL（ar/he/ur）布局 | 抽 zh/en/ar 三种 |
| NF-001/002 | 播放器反复进出 50 次的内存/泄漏 | Instruments |

## 8. 结论

Watch App 纯逻辑层与下载/存储链路在模拟器环境**全部通过（80/80 自动化 + 6/6 server 冒烟）**，UI 关键流程截图证据齐全。本轮新发现的 8 个缺陷（含 1 个 P0 安全、1 个 P0 进度）已全部修复并有回归测试兜底。剩余风险集中在真机行为（后台保活/中断/蓝牙）与无障碍改造（F-001），建议真机一轮人工回归后进入提审流程。
