# 歌词 / 播放页改动笔记

> 分支：`feat/apple-music-ttml-lyrics`
> 当前提交：`21ee730`（构建 run `49061381089` 成功）
> 产物：`/workspace/ios-build/Kumone-iOS-2.0.0.ipa`
> 目的：出问题时能按文件、按入口快速定位，不用从头翻整条链路。

---

## 0. 歌词链路总览

```
LyricResolver.resolve
  ├─ TTMLProvider（AMLL）
  ├─ AppleMusicLyrics（聆澜卡密 + 公开目录）
  └─ 平台匹配（网易云 / QQ / 酷狗）
        ↓
PlayerService.publishLyrics / installTTML
        ↓
TTMLPresentation（document + shift）
        ↓
MelismaLyricsModel.reload / push
        ↓
MelismaKit.LyricsView（install / synchronize / render）
```

切歌时顺序：`startPlaying` → 清 `lyrics` / `lyricTTML` → `loadLyrics` → `publishLyrics` → `installTTML`（可选的二次升级）。

---

## 1. 逐文件笔记

### 1.1 `Sources/Kumone/Core/Lyrics/LyricResolver.swift`

- `resolveUncached`（第 37 行）：总优先级 **AMLL TTML → Apple TTML（只认逐字）→ 用户平台顺序**。
- Apple 返回行级（没有逐字）时不再直接上屏：存进 `appleFallback`（第 40、54 行），先让平台逐字命中；平台全都没词才用 Apple 行级兜底（两处 `guard` 的 else 分支）。
- `enrich`：TTML 没翻译时调 `LyricTranslationMerger` 合并平台翻译，最多等 6 秒。
- `wrap`：`timeShiftMS` 夹在 ±600 秒，防止 `Int(Double)` 溢出 trap。

**出问题先看**：明明开了 Apple 却没有 Apple 词 → 检查 `hasWordTiming` 是否被误判；平台顺序失效 → 检查 `appleFallback` 是否提前 return。

### 1.2 `Sources/Kumone/Core/Lyrics/AppleMusicLyrics.swift`

- `resolve`（第 27 行）：卡密通道与公开目录并发，候选顺序 `[公开, 卡密]`，优先 `isWordTimed` 的那份。
- 解码后校验所有 group/word 时间 `isFinite`，否则跳过该候选。
- 返回 `ProviderLyric(platform: .appleMusic, format: .ttml, rawTTML:)`，原始 TTML 留给渲染器保留对唱/伴唱/ruby。
- `verify(card:apiOrigin:)`：设置页保存卡密前校验 `/api/music/sources`。

**出问题先看**：卡密有词但界面没词 → 看 `parsed(from:)` 是否产出空行；公开目录无词属于正常（多数曲目只在卡密里）。

### 1.3 `Sources/Kumone/Core/Lyrics/TTMLProvider.swift`

- AMLL 取词与解码；`shift` 夹 ±600 秒。
- `parsed(from:)`（第 220 行）：把 TTML 摊平成 `ParsedLyrics` 供版本校验/翻译合并；`id` 用 group 下标，和 `PlayerService.installTTML` 的翻译合并靠这个对应。

### 1.4 `Sources/Kumone/Core/Lyrics/LyricMatching.swift`

- `LyricOrigin` 增加 `wordTimed: Bool?`；`isVerbatim` 改为 `wordTimed ?? format.isVerbatim`，角标按真实逐字显示。
- `verify` 的 `shift` 可能非有限值，调用方已加 `isFinite` 保护。

### 1.5 `Sources/Kumone/Core/Lyrics/LyricTranslationMerger.swift`（新增）

- TTML 自带翻译时不动；否则从网易云（失败再 QQ）取翻译行。
- 对齐条件：时间差 ≤1.6 秒且原文相似度 ≥0.3。
- 只写 `ParsedLyrics.lines[i].translation`，TTML 文档的合并发生在 `installTTML`。

### 1.6 `Sources/Kumone/Core/Player/PlayerServiceIOS.swift`

- `loadLyrics`（第 1866 行）：**离线缓存与在线解析并行**（上游 0.4.1 #254）。离线任务先回来先上屏，在线结果到了覆盖；离线队列场景仍等待离线任务。
- `publishLyrics`（第 1940 行）：统一发布出口，先清旧 `lyricTTML`，再 `installTTML` 或平台 TTML 升级。
- `installTTML`（第 1965 行）：解码 → 校验所有主行/词时间 `isFinite` → 按 group 下标合并翻译 → 计算 shift（`isFinite` 才用）。
- `livePlaybackTime`（第 205 行）：直接读 AVPlayer 当前时间，歌词时钟用它。

**出问题先看**：歌词慢 → 离线并行是否被改回串行；TTML 角标有但界面空 → `installTTML` 是否被 `isFinite` 校验整份丢弃。

### 1.7 `Sources/Kumone/Features/Player/MelismaLyricsSurface.swift`（核心）

宿主层，所有歌词装载/同步都在这里：

- `init`：字号/焦点/亮度配置。对齐 MeloX：`mainInactive 0.26`、`lineTimingSubInactive 0.56`、`blendOpacity 0.88`、`glow`、`springBounce 0.34`。
- `configuration(lineTimingOnly:)`（第 201 行）：外观设置 + **长歌词降级档**。超过 60 行：模糊 0.6/1.2、`overscan 200`、`renderScale 0.9`、缓存 28MB；整行歌词模糊半径再收到 0.7/1.4。
- `onSeek`（第 67 行）：点击先回调 seek，再 `synchronize(seek:true, motion:.cascade)`；`cascadeSeekPending` 置 2 秒。
- `push`（第 318 行）：心跳/时钟同步。对账条件 = 渲染器空 / 歌词内容变 / TTML 指纹变 / 时长变；**不 clear、不校验归属**。点击后的 2 秒用 `player.progress`（seek 已写入目标值）而不是 AVPlayer 旧位置。
- `reload`（第 412 行）：MeloX 式 install 替换；先 `sanitized` 再 `install`；只有「没有歌词」才 `clear`；暂停时安装后补一次 `synchronize(seek:true)` + `render`。
- `setActive`（第 528 行）：歌词页/歌词窗前台状态；`automaticDisplayUpdates` 跟随，重新可见时补 seek + 渲染。
- `sanitized`（第 564 行）：时间夹 [0, 24h]、保证 `end > start + 0.01`、丢非法行、duration 归一化。**闪退的第一道防线**。
- `isRenderable`：TTML 主行/词时间都是有限值才允许用。
- `document(from:)`：`ParsedLyrics` → `LyricsDocument`；行级歌词把一个 word 铺满整行；逐字歌里补进来的整行按字符均分。
- `ttmlKey`：TTML 的轻量指纹（group 数 + shift + 首尾时间），心跳只比它，不做深比较。

**出问题先看**
| 现象 | 先看 |
| --- | --- |
| 打开歌词页闪退 | `sanitized` / `isRenderable` 是否漏了 background、翻译层的时间；渲染器 `Int(Double)` trap |
| 切歌后整首空白 | `push` 的对账条件、`reload` 是否被提前 return、`setActive` 是否卡在 false |
| 点击歌词抽搐/瞬移 | `onSeek` 的 cascade + `cascadeSeekPending` 2 秒窗口；不要恢复「心跳抢 seek」 |
| 长歌词/弹簧掉帧 | `configuration` 的 heavy 档阈值 60、blur/overscan/renderScale；流动光影也吃 GPU |

### 1.8 `Sources/Kumone/Features/Player/NowPlayingView.swift`

- `backdrop`（第 275 行）：播放器背景二选一（封面渐变 / 流动光影）。
- `IOSImmersiveLyricsColumn`（第 1903 行）：`active` 参数、`.blendMode(.plusLighter)`、`hasLyrics` 接受 TTML-only。
- 歌词页 pager（第 762 行）：`active: showLyricsOnMobile`。
- 控制栏自动隐藏：`showsImmersiveControls` + `.task(id: immersiveActivity)` 5 秒倒计时；点歌词不唤醒。

### 1.9 `Sources/Kumone/Features/Player/NowPlayingFlowingLightBackground.swift`（新增）

- MeloX 流动光影移植：3×3 `MeshGradient` + 两团 screen 光斑 + 暗角，`TimelineView(.animation)` 驱动，暂停冻结。
- `FlowingLightMotionField`：13 通道确定性运动场（按 songID）。
- **出问题**：GPU 卡顿/发热先切回「封面渐变」排除；`colors.flowing` 只有 9 个才用，否则回退双色。

### 1.10 `Sources/Kumone/DesignSystem/ArtworkPalette.swift`

- `ArtworkColors` 增加 `flowing: [SIMD3<Double>]`、`luminous`。
- `compute` 增加 3×3 分区取色；`FlowPalette` 做压暗/提饱和/发光色，全部 HSV 转换带 `isFinite` 保护。

### 1.11 `Sources/Kumone/Core/Storage/SettingsManager.swift`

新增/相关 key：

- `settings.appleTTMLLyrics`（开关）、`appleTTMLSourceName`、`appleTTMLAPIOrigin`
- 卡密：`appleTTMLCard`，存钥匙串（`AppleTTMLCardStore`），不进 UserDefaults
- `settings.mergeAppleTTMLTranslation`（合并平台翻译）
- `settings.playerBackgroundStyle`（默认 `.artworkGradient`）
- `settings.autoHideImmersiveControls`（控制栏自动隐藏）

### 1.12 `Sources/Kumone/Features/Pages/SettingsView.swift`

- 第 157 行：`Picker("播放器背景", ...)`，iOS only。

### 1.13 `Sources/Kumone/Features/Pages/LyricMatchingSettingsView.swift`

- 第 48 行：`Toggle("允许请求 Apple Music TTML 歌词")`
- 导入音源文件 / 卡密输入与保存/校验
- 第 109 行：`Toggle("合并平台翻译")`

### 1.14 `Sources/Kumone/Features/Pages/LyricsAppearanceView.swift`

- 第 120 行：`Toggle("控制栏自动隐藏")`；文案说明 5 秒无操作收起、上滑唤出、点歌词不唤醒。

### 1.15 `Vendor/melismakit-ios/Sources/MelismaKit/LyricsView.swift`

- 第 1557 行：最近行命中显式转换 `(index:, distance: CGFloat(...))`，修复 Xcode 26.6 元组类型不匹配导致的构建失败。
- 渲染行为参考：`install`（第 330 行）内部会拆旧组、清缓存、`rebuildTimeline`、bounds 有效时渲染一帧并 `wake()`；`clear`（第 358 行）会停 display link；`synchronize`（第 377 行）内部按 0.5 秒判定跳变。

---

## 2. 提交记录（近期）

| 提交 | 内容 |
| --- | --- |
| `21ee730` | 同步核心对齐 MeloX；离线歌词与在线解析并行 |
| `c6ada7c` | 渲染器空时不再校验归属，直接补装 |
| `4c59d47` | 回退到凌晨版装载逻辑；Apple 行级拦截；长歌词降级档 |
| `cdf3887` | MeloX `plusLighter` 增亮；心跳对账去抖 |
| `918722b` | 安装前消毒文档；去掉更新阶段的重入布局 |
| `f408114` | 闪退与切歌整首空白修复（NaN 保护） |
| `959ebbc` | 去掉归属校验、直接重装 |
| `6e4cc17` | 凌晨版：切歌后自愈重放空文档 |
| `f653be2` | 接入 Apple Music TTML 歌词源（iOS） |

---

## 3. 已知风险 / 排查清单

1. **打开歌词页闪退**：第一嫌疑是渲染器 `Int(Double)`。检查 `sanitized`/`isRenderable` 覆盖范围（主行、`background`、`words`、翻译层 words），以及 `time`/`duration` 是否 `isFinite`。
2. **切歌后没歌词**：
   - `push` 的对账是否因为 `installedLyrics` 提前赋值而跳过 `reload`；
   - `setActive(false)` 后是否没有再被置回 true（`onAppear`/`onChange`）；
   - `reload` 是否被「所有权/force」逻辑重新加回来（当前已删除，不要再加）。
3. **点击歌词抽搐**：不要在心跳里恢复 `drift > x → seek`；不要取消 `cascadeSeekPending` 的 2 秒窗口；点击只应触发一次 `.cascade`。
4. **掉帧**：heavy 档只影响 >60 行；如果仍卡，可再降 `renderScale` 或临时 `config.blur = false` 验证是否是模糊烘焙；流动光影本身也很吃 GPU。
5. **Apple 行级歌词被拦截**：`LyricResolver` 会先走平台。如果用户平台全关、又没有平台词，才会用 Apple 行级兜底；这是预期行为。

---

## 4. 待办（尚未入库）

- **AutoMix（智能混音）**：上游 `Sources/Kumone/Core/Player/AutoMixPlaybackBackend.swift`（948 行）和 `AutoMixPlanning.swift` 已拉到 `/tmp/automix-port/`，尚未提交。需要接进 `PlayerServiceIOS` 的取链/租约路径，并实现 `AutoMixPlaybackHost`。
- **播客**：上游 `Sources/Kumone/Core/API/MusicAPI+Podcasts.swift`、`Core/Models/Podcast.swift`、`Core/Storage/PodcastContent.swift`、`Features/Podcasts/*`。上游 0.4.x 是 UIKit 重写版，我们的 0.3.38 是 SwiftUI，需要重写页面而不是直接拷。
- **上游 0.4.1 其余修复**：iOS 评论页空白、FM/歌手/播客播放按钮、Import Source 行样式。
- **上游 0.4.2 #263**：同一专辑顺序相邻的歌无缝衔接（依赖 AutoMix，移植后一并处理）。

---

## 5. 应急回退方法（仅排障时手动执行，当前未执行）

> 下面只是以后出问题时的备用操作，不代表这些功能已被回退。
> 当前代码里流动光影、Apple TTML 都是启用状态。

```bash
# 只回退歌词宿主（会丢掉 MeloX 对齐、消毒、降级档）
git checkout 6e4cc17 -- Sources/Kumone/Features/Player/MelismaLyricsSurface.swift

# 只回退 Apple 歌词接入
git revert f653be2

# 关掉流动光影：设置 → 外观 → 播放器背景 → 封面渐变
# 关掉 Apple TTML：设置 → 歌词匹配 → 允许请求 Apple Music TTML 歌词
```

---

## 6. 构建

- 工作流：`.github/workflows/release.yml`，`workflow_dispatch` 输入 `ios_only: true`（第 9 行）。
- 免费 runner 需要仓库临时 public；构建完成后监控脚本会把仓库改回 private 并下载 artifact 到 `/workspace/ios-build/`。
- 构建使用 DerivedData 缓存；Xcode 26.6 的元组类型问题已由 `8d88aff` 修掉。
