# VistaPlayer 测试报告

日期：2026-08-15 ｜ 测试依据：`docs/TEST_PLAN.md`（248 条用例）｜ 执行方式：自动化测试 + 整包编译 + 全量静态代码审查

## 1. 测试环境

- Xcode 26.6（Swift 5），iPhone 17 Pro 模拟器（iOS 26 SDK，deployment target iOS 17）
- macOS arm64（包单元测试目标平台 macOS 14）
- MPVBridge.xcframework：ios-arm64 + ios-arm64-simulator 双 slice 就绪

## 2. 自动化测试执行摘要

| 套件 | 平台 | 结果 | 说明 |
|---|---|---|---|
| PlayerKit（50 用例） | macOS | **50/50 通过** | 状态机/连播循环/轨道级联/字幕匹配/设置/缩略图缓存 |
| MediaSources（22 用例） | macOS | **22/22 通过** | SMB URL 编解码、WebDAV PROPFIND 解析、MediaItem |
| DesignSystem（3 用例） | macOS | **3/3 通过** | OSDManager |
| MPVCore（6 用例） | iOS 模拟器 | **6/6 通过** | 生命周期/初始化管线/事件链/GLES 首帧/抽帧（真实 libmpv） |
| App 整包编译 | iOS 模拟器 | **BUILD SUCCEEDED，0 警告** | 含全部 5 个本地包链接 |

结论：已有自动化测试全绿。但 App 层（Views/AppModel/SystemIntegration，约 4100 行）**无任何测试 target**，本次对该层及包层的缺陷发现主要依靠逐文件静态审查（5 个模块全覆盖，每条发现均经代码复核排除误报）。

## 3. 问题清单总览

共确认 **30 项**真实缺陷：Critical 4、Major 9、Minor 17。其中 **18 项已直接修复并通过回归**，12 项给出修复方案（高风险或需产品决策，未动代码）。

| 编号 | 严重级 | 模块 | 问题 | 状态 |
|---|---|---|---|---|
| BUG-01 | Critical | WiFiUploadSession | 重复 query 参数使 `Dictionary(uniqueKeysWithValues:)` 崩溃（局域网内可远程触发） | ✅ 已修复 |
| BUG-02 | Critical | SMBStreamAdapter | 重复 host/share 的 SMB 服务器使端点快照构建崩溃 | ✅ 已修复 |
| BUG-03 | Critical | RemoteServer | WebDAV baseURL 强制解包，非法 host/rootPath 崩溃 | ✅ 已修复 |
| BUG-04 | Critical | GLESVideoRenderer | deinit 在 renderQueue 上执行时 `renderQueue.sync` 自杀死锁 | ✅ 已修复 |
| BUG-05 | Major | AppModel | 播放列表连播后 `currentURL` 失真：B 的进度写进 A 的历史、清断点清错文件、seek 预览图错文件 | ✅ 已修复 |
| BUG-06 | Major | GLESVideoRenderer | 销毁路径未 `EAGLContext.setCurrent`（render.h 明确为未定义行为） | ✅ 已修复 |
| BUG-07 | Major | GLESVideoRenderer | PiP 读回缓冲 `pipScratch`（1080p 约 8MB）泄漏 | ✅ 已修复 |
| BUG-08 | Major | PiPController | PiP 启动失败无 `failedToStart` 兜底，30fps glReadPixels 空转至播放结束 | ✅ 已修复 |
| BUG-09 | Major | WiFiUploadSession | 写盘错误被 `try?` 吞掉仍回 200，浏览器显示成功实则为截断文件 | ✅ 已修复 |
| BUG-10 | Major | PlayerView | 控制条自动隐藏状态机漏洞：加载超 3.5s 或按钮恢复播放后永不隐藏 | ✅ 已修复 |
| BUG-11 | Major | PlayerView/PlayerCore | mpv `video-zoom` 跨文件持久：A 放大 2× 后 B 也以 2× 显示且手势基线失真 | ✅ 已修复 |
| BUG-12 | Major | PlayerCore | `loadCurrentItem` 并发重入：前次加载的 catch 踩掉后次的 `.loading` 状态，状态机停在 idle 但引擎在播 | ⚠️ 仅方案 |
| BUG-13 | Major | PlayerCore | 上一文件过期的 `endFile(.stop)` 异步事件打断新文件加载（同源竞态） | ⚠️ 仅方案 |
| BUG-14 | Major | LocalSource | stale bookmark 续期结果被 `_ =` 丢弃，"自动续期"链路断裂 | ⚠️ 仅方案 |
| BUG-15 | Major | MPVStreamBridge | `registeredSchemes` 为进程级 static，第二个 mpv core 误判已注册 → 自定义 scheme 必然失败；registry 无对称释放 | ⚠️ 仅方案 |
| BUG-16 | Minor | AppModel | 播放中直接打开新文件不兜底保存进度（最多丢 5s） | ✅ 已修复 |
| BUG-17 | Minor | MPVController | 日志写盘用旧版 `write(_:)`（I/O 错误抛 NSException 崩溃） | ✅ 已修复 |
| BUG-18 | Minor | AppSettings | 高级选项解析不去 `\r`，CRLF 文本把回车透传给 mpv | ✅ 已修复 |
| BUG-19 | Minor | PlayerCore | `seek(to:)` 不做下界钳制，position 可短暂为负 | ✅ 已修复 |
| BUG-20 | Minor | HomeView/MediaSourceBrowserView | URL 输入框成功后不清空，残留上次文本 | ✅ 已修复 |
| BUG-21 | Minor | WiFiUploadSession | 客户端断连留下无标记的半成品文件 | ✅ 已修复（随 BUG-09） |
| BUG-22 | Minor | AppModel | 历史抽帧兜底与注释不符（注释 10%，实现 0s/10s），<10s 短片永远无封面 | ⚠️ 仅方案 |
| BUG-23 | Minor | AppModel | 历史抽帧串行链不响应取消，离屏卡片堵链拖慢出图；重复条目不二次查缓存 | ⚠️ 仅方案 |
| BUG-24 | Minor | AppModel | `open(historyItem:)` 书签/路径均失败时静默无反馈 | ⚠️ 仅方案 |
| BUG-25 | Minor | PlayerView | 暂停态长按可触发"2× 播放中"横幅；boost 期间改速被旧值覆盖 | ⚠️ 仅方案 |
| BUG-26 | Minor | RootTabView | 设置页切换语言被踢回首个 Tab（TabView 无 selection 绑定） | ⚠️ 仅方案 |
| BUG-27 | Minor | WiFiUploadServer | `stop()` 不断开存量连接；`securityCode` 跨线程读写（`nonisolated(unsafe)`） | ⚠️ 仅方案 |
| BUG-28 | Minor | 多处 | ThumbnailExtractor.isReady 跨线程无同步/失败不复位；MPVNode.intValue 对 NaN/Inf 可 trap；WebDAV 文件名含 `%` 编码错误、`contains("200")` 判成功；SMB streamURL 兜底强解；SubtitleMatcher 缺词边界（`Movie2.eng.srt` 误配）；LocalSource 从不 stopAccessing 且 roots 累积；ThumbnailCache 取下标 `[0]`；EventBus 外的 stop 后残留 position 事件 | ⚠️ 仅方案 |

## 4. 已修复项明细（含回归验证）

回归结果：PlayerKit 50/50、MPVCore 模拟器 6/6、App 整包编译成功且 **0 警告**（含修复中顺带清零的 5 条并发/Sendable 警告）。

| 编号 | 文件 | 修复说明 |
|---|---|---|
| BUG-01 | `VistaPlayer/SystemIntegration/WiFiUploadSession.swift` | 改用 `Dictionary(_:uniquingKeysWith:)`，重复参数取首个 |
| BUG-02 | `VistaPlayer/SystemIntegration/SMBStreamAdapter.swift` | 同上，重复端点保留首条 |
| BUG-03 | `VistaPlayer/Models/RemoteServer.swift`、`VistaPlayer/Views/MediaSourceBrowserView.swift` | `makeSource` 改返回可选，guard 替代强解；浏览器目的页加"服务器地址无效"兜底视图 |
| BUG-04 | `Packages/MPVCore/Sources/MPVCore/GLESVideoRenderer.swift` | 引入 `DispatchSpecificKey` 队列身份标记：deinit 在 renderQueue 上时内联清理，否则走 sync；消除自杀死锁 |
| BUG-06 | 同上 | 销毁路径（`destroyRenderContextOnQueue`/`destroyFramebuffer`）先 `EAGLContext.setCurrent`，销毁后置 nil |
| BUG-07 | 同上 | 销毁时 `pipScratch.deallocate()` 并清空 pipPool |
| BUG-08 | `VistaPlayer/SystemIntegration/PiPController.swift` | 实现 `failedToStartPictureInPictureWithError`，失败即摘除帧读回 handler |
| BUG-09/21 | `VistaPlayer/SystemIntegration/WiFiUploadSession.swift` | 写盘失败删除半成品并回 507；`cleanup` 对未收满 `contentLength` 的文件同样删除 |
| BUG-10 | `VistaPlayer/Views/PlayerView.swift` | 播放/暂停按钮补 `scheduleHide()`；新增 `onChange(of: info.state)` 在进入 `.playing` 时重新武装自动隐藏 |
| BUG-11 | `Packages/PlayerKit/Sources/PlayerKit/PlayerCore.swift` | `loadCurrentItem` 加载新文件时 `setVideoZoom(1.0)` 复位 |
| BUG-05/16 | `VistaPlayer/AppModel.swift` | 新增 `playingURL`（以 `core.currentIndex` 实际在播项为准）；进度落盘/清断点/缩略图缓存键改用它；`fileLoaded` 时补登记非首文件历史；抽帧器随切集重开；`open(urls:)` 开头先 `saveProgress()` |
| BUG-17 | `Packages/MPVCore/Sources/MPVCore/MPVController.swift` | 日志写盘改 `try? write(contentsOf:)`（throwing 版本） |
| BUG-18 | `Packages/PlayerKit/Sources/PlayerKit/AppSettings.swift` | 解析时显式去除 `\r` |
| BUG-19 | `Packages/PlayerKit/Sources/PlayerKit/PlayerCore.swift` | `seek(to:)` 钳制 `max(0, …)` |
| BUG-20 | `VistaPlayer/Views/HomeView.swift`、`MediaSourceBrowserView.swift` | 打开成功后清空 `urlText` |
| BUG-29 | `VistaPlayer/SystemIntegration/WiFiUploadSession.swift` | 增量编译暴露的 actor 隔离警告：`UploadSession` 声明为 `nonisolated`（其状态本就只由 NWConnection 串行回调访问，与 SMBStreamAdapter 同一模式），消除"后台队列调用 MainActor init"的隔离违规隐患 |
| BUG-30 | `VistaPlayer/SystemIntegration/RuntimeLocalization.swift` | `LanguageBundle` 补 `@unchecked Sendable` 重述（消除编译警告） |

修改前备份：大部分原件在 `tmp/test-backup/`（AppModel.swift 与 MediaSourceBrowserView.swift 为事后补充快照，原始改动内容以本表为准）。

## 5. 未修复项与修复方案

### BUG-12/13（Major，PlayerCore 加载竞态，建议优先处理）

根因：加载链路无"代次（generation）"守卫，引擎事件异步上抛且不带文件标识。
方案：在 `PlayerCore` 引入单调递增 `loadGeneration`，`loadCurrentItem` 入口取值，catch/事件处理前比对代次，过期即丢弃；或在 `EngineEvent.endFile` 中携带 URL，`handleEndFile` 校验与当前项一致才生效。需同步补 `PlayerCoreTests` 的竞态用例（MockEngine 可精确复现事件交错）。因涉及状态机核心路径、需新增测试护航，本轮未直接改。

### BUG-14（Major，LocalSource bookmark 续期断链）

方案：`restoreRoot` 签名改为返回 `(url: URL, refreshedBookmark: Data?)`，调用方（`AppModel.restoreLocalRoots`/`addLocalRoot`）回存新值。注：`AppModel.restoreLocalRoots` 目前已在恢复后统一重建 bookmark 回存，实际风险被部分对冲，故降级处理。

### BUG-15（Major，MPVStreamBridge）

方案：`registeredSchemes` 改为以 mpv 句柄地址为 key 的字典（或挪为 `MPVController` 实例属性）；registry 的 `passRetained` 在 core 销毁路径（`terminate`）对称 `release`。

### BUG-22/23/24（Minor，AppModel）

- BUG-22：`extractHistoryFrame` 兜底改为 `duration * 0.1`（与注释一致），并对短片钳制在时长内。
- BUG-23：链上任务响应 `Task.isCancelled` 并在入链后复查缓存；或改 `.task(id:)` 由 SwiftUI 管理取消。
- BUG-24：`resolveURL` 失败时 `osd.show(L("无法打开该文件"))`，与 `openRemote` 行为对齐。

### BUG-25/26（Minor，UI 交互，需产品确认）

- BUG-25：长按手势 guard 加 `info.state == .playing`；`stopSpeedBoost` 仅在倍速未被外部修改时恢复旧值。
- BUG-26：`RootTabView` 增加 `@State selection` 绑定，语言切换重建后保持当前 Tab。

### BUG-27（Minor，WiFiUploadServer）

`stop()` 遍历取消存活 session（server 持有弱引用集合）；`securityCode` 读写收敛到单一线程或加锁。

### BUG-28（Minor 集合）

逐项方案：ThumbnailExtractor `isReady` 在 queue 上读写或失败时复位；`MPVNode.intValue` 对非有限 Double 先 `isFinite` 守卫；WebDAV 路径编码改用不含 `%` 的字符集再手动补 `%25`、状态码按 token 解析；`SMBSource.streamURL` 兜底去强解；SubtitleMatcher 前缀匹配后校验分隔符边界；LocalSource 增加配对 `stopAccessing` 与 roots 去重；ThumbnailCache 用 `first` 替代 `[0]`；PlayerCore stop 后丢弃过期 position/轨道事件。

## 6. 覆盖缺口与后续建议

1. **App 层无测试 target**（最大缺口）：建议新建 `VistaPlayerTests`（XCTest），优先覆盖 `AppModel` 的断点规则/历史写库/`playingURL` 逻辑（均可注入 mock 单测），再补 XCUITest 跑 TEST_PLAN §3 的 54 条 UI 用例。
2. **真实环境联测未执行**：SMB/WebDAV 实机、WiFi 上传浏览器端、PiP、中断恢复等需按 TEST_PLAN §4/§5 在真机手动执行（共 45 条 P0/P1 用例）。
3. **非功能测试未执行**：内存（mpv 实例/抽帧链/PiP 读回）、起播耗时、长播稳定性，建议用 Instruments + TEST_PLAN §6 基线。
4. 本次修复均通过编译与既有测试回归，但 **BUG-05/09/10/11 的行为正确性建议真机复测**（连播历史写库、大文件上传、控制条隐藏、缩放复位）。
