# Changelog

每个版本必须在此记录变更；发布流程会提取对应版本的段落，作为 GitHub Release
正文并渲染进 Sparkle appcast 的更新说明。段落格式：`## <版本号> - <日期>`，条目必须写成单行。

每个版本先写完整的**英文**部分（`### Added` / `### Fixed` / `### Improved`），再用一条
`---` 分隔，随后是完整的**中文**部分（`### 新增` / `### 修复` / `### 改进`）。英文块与中文块
的条目一一对应、顺序一致。（0.3.19 起采用此双语分块格式；更早的版本沿用旧的中英交替格式。）

## Unreleased

## 2.1.0 - 2027-01-02

### Fixed

- Update check now falls back to the release page when the GitHub API is unreachable, instead of reporting a loading failure.
- Lyrics matching settings no longer show the extra explanatory notes.

### Improved

- Immersive player artwork sits higher and scales proportionally on large and small iPhones, keeping the same look as on iPhone 14 Pro.

---

### 修复

- 检查更新在 GitHub 接口不通时自动改走发布页，不再报数据加载失败。
- 歌词匹配设置页删掉多余的说明文字。

### 改进

- 沉浸播放页大封面上移，并按大屏小屏等比缩放，效果与 iPhone 14 Pro 上一致。


### Added

- The lyrics component switch moved from the player page features to the main settings page, directly under player page mode, and now uses the same picker as audio quality.
- 推荐, 精选, 漫游, 搜索 and 我的 use the system inline-large title style: the title sits higher, collapses together with the bar, and leaves room for a trailing settings button, which only 我的 has.
- The iOS job builds with Xcode 27 against the iOS 27 SDK, so the system tab bar, navigation bars and sheets adopt the current Liquid Glass materials.

### Fixed

- The tab bar keeps its five plain tabs: the search role that split search into a separate button is reverted.

### Improved

- The vendored Metal lyrics component is updated from MelismaKit 1.2.0 to 1.3.0 (cleaning and repair fixes, privacy manifests, DocC catalogs, timing cleanup); the legacy component is untouched.

---

### 新增

- 歌词组件开关从播放页功能移到设置主页面「播放页模式」正下方，改用和音质相同的 Picker。
- 推荐、精选、漫游、搜索、我的改用系统 inline-large 大标题：标题位置更靠上、随导航栏收起，右侧留出设置按钮，且该按钮只在「我的」出现。
- iOS 构建改用 Xcode 27 / iOS 27 SDK，系统底部栏、导航栏和弹窗自动采用最新的液态玻璃材质。

### 修复

- 底部栏保持五个普通标签，把搜索拆成独立按钮的 search role 已还原。

### 改进

- 内置的 Metal 歌词组件从 MelismaKit 1.2.0 升到 1.3.0（清理与修复规则、隐私清单、DocC、计时清理）；旧版组件未改动。

## 0.3.111 - 2026-12-07

### Fixed

- The progress bar maps the finger position directly to the track position. Dragging used to be computed as "start fraction + movement", where the start fraction was the current playback position rather than the finger's landing point: tapping the middle did not jump, and a small movement was treated as a drag that seeked back to where it started — the bar appeared to jump to the end, then snap back.

---

### 修复

- 进度条改成手指位置直接映射歌曲位置。以前按「起点比例 + 位移」算，起点取的是**当前播放位置**而不是触点：点中段不跳，手指稍微一动又被当成拖动、松手 seek 回原处，表现就是「先跑到满格再弹回去」。

## 2.0.4 - 2026-12-07

### Fixed

- Lyrics no longer vanish after switching tracks. Two compounding causes: the resolve-failure loop kept bumping `resolveGeneration`, which invalidated every pending lyrics task; and the smart-match resolver was hard-cancelled at the 10-second UI timeout, so a slow resolve never finished and never reached the cache. The resolver now runs unstructured — the wait cap (20 s) only hands the UI to the empty state, the resolver keeps running, and a late result is published as soon as it lands while the same track is still current.
- Preloaded URLs are cached immediately; the HEAD reachability probe moved to the background and purges the entry only when it confirms a dead URL. The probe used to block the write for up to 3 seconds, so switching songs often missed the cache and re-resolved — the "waits several seconds instead of playing instantly" report.
- The 30-second "no audio, skip to next" timeout is removed. Audio stalling now stays on the song; genuine dead addresses are still handled by the per-track lower-quality / play-next / toggle-source strategy with bounded attempts. This was the direct source of "cannot play, keeps auto-switching songs".
- Playback no longer participates in the song cache at all — no reads, no writes; only downloaded files play offline. The cache toggle and size limit are removed from the storage screen, which keeps a clear button for leftover entries from older versions.

---

### 修复

- 歌词不再切歌后一直不出现。两个叠加的根因：取链失败循环不断递增 `resolveGeneration`，把所有待处理歌词任务作废；智能匹配解析器在 10 秒 UI 超时处被硬取消，慢解析永远跑不完也进不了缓存。解析器现在无结构化运行——等待上限（20 秒）只负责把界面交给空态，解析器继续跑，迟到结果在这首歌还在当前位置时立即发布。
- 预解析地址立刻入缓存；HEAD 可达性探测移到后台，确认死链才删条目。探测以前挡在写入前最多 3 秒，切歌时缓存常常还没落，秒播变成「等几秒再解析」。
- 移除「30 秒无声自动切下一首」。音频卡住就停在原地；真正的死地址仍由每首歌有上限的降档/下一首/换源策略兜底。这就是「无法播放一直自动换歌」的直接来源。
- 播放链路彻底不参与歌曲缓存——不读不写；只有下载的文件离线可播。存储页的缓存开关与上限一并移除，保留清除按钮用于清理历史版本遗留条目。

## 2.0.3 - 2026-12-07

### Build fix

- The seek-settle check reads `lastSeekAt` / `lastSeekTarget` with explicit `self` inside the periodic-time-observer closure.

---

### 构建修复

- 采样闭包里的 `lastSeekAt` / `lastSeekTarget` 补上显式 `self.`。

## 2.0.2 - 2026-12-07

### Fixed

- The source-switch loop is dead: the resolved-URL cache now records which script produced each entry, and a lookup whose entry belongs to a blacklisted script deletes the entry and misses instead of serving the same dead URL forever. `handleItemFailure` also purges every cache entry for the track the moment an LX address fails to play, and the preload-hit failure path purges the whole track too. This was the "keeps switching against the same source, other songs keep switching and never play, only a full restart recovers" loop.
- The seek-settle window uses `duration(to:)`, a required `InstantProtocol` member, instead of the subtraction operator.

---

### 修复

- 换源死循环根除：地址缓存条目记录产出脚本；命中时如果脚本在黑名单里，条目直接删除、按未命中处理。地址播放失败时，`handleItemFailure` 立刻清掉这首歌的全部地址缓存，预加载命中失败同样整歌清除。这就是「一直对着同一个音源换源、其他歌也一直换源不播放、只有大退才好」的根因。
- seek 落定窗口改用 `InstantProtocol` 必需成员 `duration(to:)`，不再依赖减法运算符。

## 2.0.1 - 2026-12-07

### Build fix

- `ContinuousClock.Instant` has no `distantPast`; the seek-settle anchor initialises with the current clock time instead (the settle window is long expired by the first seek).


### Fixed

- Lyrics: a document is only installed when the player itself says it belongs to the current track (`lyricsTrackID`). Every cross-track timing gap — the moment the new lyrics arrive while the old document is still referenced — used to install the stale document with its ~1 s entry animation, which looked like the previous song's lyrics flashing on screen.
- Navigation: a single tap can now advance the stack by at most one page per frame. The album card on an artist page sits in a horizontal scroll view where `NavigationLink(value:)` occasionally double-fires, pushing the same artist page again on top of the album; the duplicate push inside the same frame is now dropped, so the album you tapped is what appears.
- Progress bar: ported Yingxia's `MusicScrubber` verbatim, including the piece that was missing — after releasing, the bar holds at the seek target (`seekingTo`) until the reported position catches up. AVPlayer's samples between seek start and settle are unreliable (they can report the item duration as the current time, which filled the bar instantly and then snapped back); the player now also drops samples more than 1.5 s away from the seek target during the 1.2 s settle window, which protects the lyrics cursor too.
- Immersive transport: play/pause, previous and next are ported from Yingxia's player — 30/44/30 pt glyphs in uniform 72 pt frames, hit area inset to the glyph, `symbolEffect(.replace)` on the play/pause swap. No loading spinner: the play/pause button stays as-is.
- Removed the playback diagnostics entry from Settings and its two support files.

---

### 修复

- 歌词：只有播放器认定「这份歌词属于当前这首歌」时才装载（新增 `lyricsTrackID` 归属校验）。切歌瞬间新歌词到达、旧文档还挂在引用上的任何时序交错，以前都会把旧文档装进去并带约一秒的入场动画——表现就是新歌词出来时上一首闪了一下。
- 导航：一次点击每帧最多推进一页。歌手页的专辑卡片在横向滚动区里，`NavigationLink(value:)` 偶发双触发，把同一个歌手页又盖在专辑上；同一帧内混进来的重复 push 现在直接丢弃，点到的专辑就是看到的页面。
- 进度条：按 Yingxia 的 `MusicScrubber` 原样移植，补上了之前缺的一块——松手后进度条停在 seek 目标（`seekingTo`）上，等播放器报告的位置追上来再交还。AVPlayer 在 seek 落定前的采样不可信（可能把条目时长当成当前时间，进度条瞬间跳满再弹回）；播放器同时在 1.2 秒落定窗口内丢弃离目标超过 1.5 秒的采样，歌词游标也一并受保护。
- 沉浸页控制键：播放/暂停、上一首、下一首按 Yingxia 的播放器移植——30/44/30 pt 字形、统一 72 pt 框、热区收到图标附近、播放/暂停切换用 `symbolEffect(.replace)`。不加缓冲转圈，按钮保持原样。
- 移除设置页的播放诊断入口及其两个支撑文件。

## 2.0.0 - 2026-12-07

### Changed

- Display version becomes 2.0.0 with an incrementing build number. From this tag on the marketing version is fixed at 2.0.0 while `CFBundleVersion` keeps growing with the commit count.
- Fixed a build failure introduced with the request gate: `Result<String, String>` is not accepted by `CheckedContinuation.resume(with:)` because `String` is not an `Error`. The gate now takes the value and failure reason as plain strings and wraps the failure itself.

---

### 变更

- 显示版本从 2.0.0 开始，构建号继续递增。从这个 tag 起 `CFBundleShortVersionString` 固定为 2.0.0，`CFBundleVersion` 按提交数增长。
- 修复取链闸门导致的编译失败：`CheckedContinuation.resume(with:)` 不接受 `Result<String, String>`，因为 `String` 不是 `Error`。闸门改为直接收「值 + 失败原因」两个字符串，失败在闸门内部包成 `LxError`。

## 0.3.110 - 2026-12-07

### Fixed

- Every candidate URL inside the failure path is now validated before playback, not just the downgrade retries: once any strategy has run (a lower quality, a delayed retry), `resolveURL` switches to validation mode for the rest of that track.

---

### 修复

- 失败策略里的每个候选地址都会先验证可播，不再只覆盖降档重试：只要已经执行过任一策略（降档或延迟重试），这首歌后续的取链都会开启地址验证。

## 0.3.109 - 2026-12-07

### Changed

- The failure path now follows lx-y-music's default order literally: `lowerQuality` → `playNext` → `toggleSource`. `togglePlatform` is skipped because the scripts only declare NetEase (wy).
- `delayRetry`: when every script fails, wait 2–6 seconds (random) and resolve once more before declaring the song unplayable.
- `addLoadTimeout`: if nothing is audible 30 seconds after playback starts, advance to the next track.
- `triedUrls`: URLs already attempted are never tried twice within one resolve.
- Resolved URLs are cached by `trackID_quality` in `url-cache.json` (30-minute TTL, 200 entries), matching `getMusicUrl` / `saveMusicUrl`; a cached URL that fails to play is removed.
- Per-request plugin timeout lowered from 10 s to 8 s, matching `PLUGIN_TIMEOUT_MS`.

---

### 变更

- 失败路径严格按 lx-y-music 的默认顺序：`lowerQuality` → `playNext` → `toggleSource`。`togglePlatform` 跳过，脚本只声明网易云。
- `delayRetry`：所有脚本都失败时，随机等 2–6 秒再取一次，之后才判这首歌播不了。
- `addLoadTimeout`：开播 30 秒还没有声音，切下一首。
- `triedUrls`：一次解析里已经试过的地址不重复试。
- 解析出的地址按 `歌曲id_音质` 存进 `url-cache.json`（30 分钟有效，最多 200 条），对应 `getMusicUrl` / `saveMusicUrl`；缓存地址播放失败会被删掉。
- 单次请求超时从 10 秒降到 8 秒，对齐 `PLUGIN_TIMEOUT_MS`。

## 0.3.108 - 2026-12-07

### Added

- Background audio cache queue, modelled on WellMusic's `AudioCacheManager`: the player only enqueues after playback starts; a serial drain downloads one whole track at a time, waits 30 seconds from enqueue before touching the network, skips work already downloading or already cached, and backs off for 10 minutes after a failure. Entries under 512 KB are treated as invalid responses instead of being stored.

---

### 新增

- 后台音频缓存队列，照 WellMusic 的 `AudioCacheManager` 实现：播放成功后只入队，由串行队列一次下载一整首；从入队起等 30 秒才碰网络，正在下载或已有完整文件的跳过，失败后冷却 10 分钟不再重试；小于 512 KB 的响应视为无效，不写入缓存。

## 0.3.107 - 2026-12-07

### Fixed

- Playback only reads the audio cache now, never writes it. The write path moved out of the player: WellMusic's AudioCacheManager queues whole-file downloads on a separate serial queue with a 30-second start delay, while our CachingAudioResourceLoader wrote while streaming — the source of truncated files, damaged entries and a stuck actor.
- New lyrics force a document reinstall from the persistent layer. When a track changed, the lyric page's opacity/layout transition could skip the inner subscription, leaving the previous song's lyrics (or a blank page) until the now-playing screen was closed and reopened.

---

### 修复

- 播放只读缓存，不再边播边写。写入从播放器里摘掉了：WellMusic 的 AudioCacheManager 是把整首下载放进独立串行队列、还延迟 30 秒才开始，而我们的 CachingAudioResourceLoader 是边播边写——半截文件、损坏条目、actor 被占住都出在这里。
- 新歌词到达时从常驻层强制重装文档。切歌时歌词页有 opacity/布局切换，子层订阅可能被跳过，表现就是上一首的歌词（或空白）一直留着，退出播放页再进来才出现。

## 0.3.106 - 2026-12-07

### Changed

- Playback no longer reads or writes the audio-file cache at all. lx-y-music only stores the resolved URL (keyed by `musicId_quality` in `utils/data.ts`); it never keeps the audio. The player now matches that: the cache path is a compile-time `false`, the storage screen shows "disabled" instead of a toggle, and only downloaded tracks stay offline.

---

### 变更

- 播放链路完全不读写音频文件缓存。lx-y-music 只保存解析出的播放地址（`utils/data.ts` 里以 `歌曲id_音质` 为键），从不保留音频本体；播放器现在与它一致：缓存分支恒为 `false`，存储页显示「已停用」而不是开关，只有手动下载的歌保持离线可用。

## 0.3.105 - 2026-12-07

### Changed

- Audio-file caching is off by default, with a one-time migration for existing installs. It stores whole tracks on disk, and the failures it caused — truncated files treated as complete, cleanup holding the `AudioCache` actor, damaged entries freezing playback at "resolving" — all pointed at the same workaround: clear the song cache. lx-y-music only caches the resolved URL (keyed by `id_quality`), never the audio itself; this now matches that. Downloaded songs still play offline through DownloadManager.

---

### 变更

- 音频文件缓存改为默认关闭，并对已安装用户做一次性迁移。它把整首歌存到本机，出过的问题都指向同一个解法——清缓存：半截文件被当成完整副本、清理任务长期占住 `AudioCache`、损坏条目让播放停在「解析中」。lx-y-music 只缓存解析出的播放地址（`id_音质` 作为键），不缓存音频本体；现在与它一致。手动下载的歌仍可离线播放，走 DownloadManager。

## 0.3.104 - 2026-12-07

### Fixed

- The album card on an artist page is a `NavigationLink` again, as before. The previous change routed it through `openDestination`, which also dismissed the now-playing screen and de-duplicated the path — not what an in-page album tap should do.

---

### 修复

- 歌手页的专辑卡片改回 `NavigationLink`，恢复原来的跳转行为。上一版改成 `openDestination` 会顺带关闭播放页、并对路径去重，不是页内点专辑该有的行为。

## 0.3.103 - 2026-12-07

### Fixed

- Quality fallback now matches lx-y-music's `tryGetMusicUrlWithFallback` literally: the chain walks every lower tier the script declares (flac → 320k → 192k → 128k) before giving up. Only a rate-limit error leaves the chain immediately, exactly like its `tooManyRequests` branch. Treating a timeout as "source unavailable" skipped tiers that would have played.

---

### 修复

- 音质降级严格对齐 lx-y-music 的 `tryGetMusicUrlWithFallback`：脚本声明支持的更低档位逐级试完（flac → 320k → 192k → 128k）才算失败。只有限流会立即跳出，对应它的 `tooManyRequests` 分支。之前把超时也当成「源不可用」，跳过了本可以播的档位。

## 0.3.102 - 2026-12-07

### Fixed

- The failure path now follows lx-y-music's strategy order literally: lowerQuality walks the whole ladder (master → flac → 320k → 192k → 128k) before toggleSource, and source switching allows 5 attempts, matching `player.toggleSourceMaxRetry`.
- Each candidate address is validated with a HEAD request during the failure path (lx-y-music's `validateAudioUrl`), so a dead CDN link is skipped instead of being handed to the player.

---

### 修复

- 失败路径严格按 lx-y-music 的策略顺序执行：lowerQuality 走完整阶梯（母带 → flac → 320k → 192k → 128k）之后才 toggleSource，换源次数对齐 `player.toggleSourceMaxRetry` 的默认值 5。
- 失败路径里的每个候选地址都用 HEAD 验证（对应 lx-y-music 的 `validateAudioUrl`），死链直接跳过，不再交给播放器试。

## 0.3.101 - 2026-12-07

### Fixed

- Every URL request now has a hard 10-second deadline. Scripts set their own HTTP timeouts (15 s for some, and aggregators try several endpoints in sequence); a stuck request used to block playback with no feedback.
- When a resolved URL refuses to play, the player now lowers the quality by one tier before switching scripts, matching lx-y-music's `lowerQuality` → `toggleSource` order. One downgrade per track.
- The downgrade ladder is explicit: master/hi-res → flac → 320k → 192k → 128k, and stops at the bottom.

---

### 修复

- 每次取链加 10 秒硬超时。脚本自己的 HTTP 超时是 15 秒，聚合源还会串行试多个接口；请求挂住时播放没有任何反馈。
- 地址打不开时先降一档音质再换脚本，与 lx-y-music 的 `lowerQuality` → `toggleSource` 顺序一致；每首歌只降一次。
- 降档阶梯写死：母带 / Hi-Res → flac → 320k → 192k → 128k，到底为止。

## 0.3.100 - 2026-12-07

### Improved

- A timing-out or rate-limited script is dropped immediately instead of being asked for a second quality tier. One script could burn two full 15-second timeouts before the next one was even tried.
- Scripts that time out twice in a row are moved to the back of the chain for the rest of the session; one success restores their position. The saved order is untouched.
- Preloading the next track now waits until the current song is actually audible (2 s of progress) and no main resolve is running. Two requests never sit in the same script's execution queue at once.
- Switching sources now says why: "previous source timed out, switched to lx-cit · lossless" instead of just naming the new script.

---

### 改进

- 超时或被限流的脚本直接跳过，不再向它要第二档音质。以前一个脚本能先耗掉两个完整的 15 秒超时，才轮到下一个。
- 连续超时两次的脚本在本次会话里挪到音源链队尾，成功一次立即恢复；存储里的顺序不变。
- 下一首预解析改为等当前歌曲真正出声（进度 2 秒）且没有主解析在跑时才启动，两个请求不会再同时压在同一个脚本的执行队列上。
- 换源提示带上原因：「上一个音源超时，已换到 lx-cit · 无损」，不再只报新脚本名。

## 0.3.99 - 2026-12-07

### Fixed

- Playback no longer hangs on the cache layer: the audio-cache lookup and the offline-copy lookup now have a two-second soft deadline. If either is still busy (a large cache directory, a cleanup pass holding the actor), the player treats it as a miss and resolves over the network instead of sitting at "resolving" with 0 attempts and zero progress.
- Clearing the song cache used to be the only workaround; it is no longer required.

---

### 修复

- 播放不再卡在缓存层：音频缓存查询和离线副本查询加了 2 秒软超时。任一查询仍被占着（缓存目录太大、清理任务正占着 actor），就当作没有缓存，直接走网络解析，不再停在「解析中、0 次尝试、进度 0」。
- 以前只能靠「清理歌曲缓存」恢复，现在不需要了。

## 0.3.98 - 2026-12-07

### Fixed

- The playback diagnostics entry no longer breaks the iOS build: its state lived inside the macOS-only `#if` block, so `showsPlaybackDiagnostics` did not exist when compiling for iOS.

---

### 修复

- 播放诊断入口不再导致 iOS 编译失败：它的状态被误放进 `#if os(macOS)` 块里，iOS 编译时 `showsPlaybackDiagnostics` 不存在。

## 0.3.97 - 2026-12-07

### Fixed

- A normal song is no longer treated as a cloud upload just because the response carries a `pc` key. Only a payload with a real `fileName` counts, so songs that used to be pushed onto the official source (which gives non-members a trial or nothing at all) go through the imported LX scripts again.
- The cloud marker survives persistence: encoding writes a `fileName` placeholder instead of an empty object, which used to decode back as "not cloud".
- When the official source returns no URL, or only a 30-second trial, the player now asks the imported scripts for a full address before giving up.

### Added

- Settings → Diagnostics → Playback Diagnostics: one tap collects the current track, cloud flag, privilege, playback state, every resolve attempt, the script list and the quality preferences into a plain-text report you can copy and send.

---

### 修复

- 普通歌曲不再因为响应里带了 `pc` 键就被当成云盘：只有带真实 `fileName` 的 payload 才算。之前被误判的歌会被推去官方音源，非会员只能拿到试听或干脆拿不到地址，表现就是整首播不了；现在会重新走导入的 LX 脚本。
- 云盘标记可以正确持久化：编码时写入带 `fileName` 的占位，不再写空对象——空对象在下次启动解码回来是「非云盘」。
- 官方接口没给地址、或只给 30 秒试听时，先用导入的脚本要一次完整地址，拿不到才判失败。

### 新增

- 设置 → 诊断 → 播放诊断：一键收集当前歌曲、云盘标记、权限、播放状态、每一次取链尝试、脚本列表和音质偏好，生成纯文本报告，复制即可发送。

## 0.3.96 - 2026-12-07

### Fixed

- Playback info no longer reports "Official source" while a song is still being resolved: the report now carries an explicit phase, and the panel shows "Resolving playback address" until a source actually answers.
- The diagnostics report is reset the moment a track changes (in `startPlaying`) instead of inside `resolveAndLoad`, which returns early on stale generations and direct local playback, leaving the previous song's source on screen.
- Playback info ignores a report that belongs to another track instead of rendering it.
- Tapping an album on an artist page opens that album. The card is now a plain button routed through `openDestination`; as a `NavigationLink` inside a horizontal scroll view it could resolve to the neighbouring "similar artists" link and push another artist page.
- Returning from an album or artist page opened inside the now-playing screen keeps the lyrics page you were on. The entry reset now runs once per presentation instead of on every `onAppear`.

---

### 修复

- 歌曲还在解析时，播放信息不再显示「官方音源」：报告新增解析阶段，拿到地址之前显示「正在解析播放地址」。
- 报告重置从 `resolveAndLoad` 挪到切歌那一刻。`resolveAndLoad` 在过期任务、直接播放本地文件等路径上会提前返回，报告就停在上一首，界面显示的是上一首的音源。
- 播放信息遇到不属于当前歌曲的报告直接忽略，不再照旧渲染。
- 歌手页点专辑打开的是该专辑。卡片改成显式按钮、走 `openDestination`；原来在横向滚动里用 `NavigationLink`，命中可能落到相邻的「相似歌手」链接上，于是又 push 出一个歌手页。
- 在播放页从歌词进入专辑/歌手再返回，保持在歌词页。入口复位改成每次打开只做一次，不再每次 `onAppear` 都打回大封面。

## 0.3.95 - 2026-12-06

### Fixed

- Preloading the next track's direct URL now starts 1.5 s after playback begins and retries with backoff (1.5/3/6/12 s). It used to wait until the sixth second and give up for the whole song if the main resolve happened to be running, so a track change still waited for a fresh resolve.
- A preloaded URL is probed with a HEAD request before it is cached, so a CDN 403 or expired signature no longer causes a failed playback followed by a second resolve.
- Preloading resolves in silent mode: it no longer writes the current song's diagnostics, last error, or script name, which used to show a stray "2 attempts" and an unrelated failure in Playback Info.
- The cached platform is restored on a preload hit, so a cross-platform URL is no longer labelled as an official NetEase address.
- Lyrics clock recovery: when the renderer's internal time drifts more than a second from the player, the surface force-re-anchors instead of waiting for the next 0.5 s continuity check. This fixes word-by-word highlighting frozen on an early line while the vocal has moved several lines ahead.
- The lyrics model rebinds idempotently; a `onAppear`/`onDisappear` pair arriving out of order (page turn in the TabView, push to an artist page) no longer tears down the heartbeat and clock subscriptions for good.
- Tapping a lyric line now falls back to the nearest row, so taps on whitespace, or during a scroll/spring animation, seek instead of silently doing nothing.
- Removed a SwiftUI tap gesture wrapped around the whole lyric column that competed with the renderer's own tap-to-seek.
- `currentTrack` is published after `progress` and `lyrics` are updated, so the lyric driver no longer installs the previous song's document at the previous position before the new lyrics arrive.

---

### 修复

- 下一首直链预解析提前到开播后 1.5 秒，并按 1.5/3/6/12 秒退避重试。以前固定等第 6 秒，且撞上主播放解析时直接跳过、整首歌都不再补，切歌仍然要现场解析一次。
- 预解析地址在写入缓存前先做一次 HEAD 探测，CDN 403 或签名过期不会再出现「命中死链 → 播放失败 → 再解析一次」。
- 预解析走静默模式：不再写当前歌曲的解析记录、失败原因和脚本名，播放信息里不会再出现多出来的「2 次」和一条无关的失败。
- 命中预解析缓存时恢复取流平台，跨平台地址不会再被标成网易云官方地址。
- 歌词时钟自愈：渲染器内部时间与播放器偏差超过 1 秒时强制重锚，不再等下一次 0.5 秒连续性判断。修「逐字还停在第一句、人声已经唱到第五句」。
- 歌词 model 改为幂等重绑：TabView 切页、播放页内 push 歌手页导致的 onAppear/onDisappear 错序，不再永久摘掉心跳和时钟订阅。
- 点击歌词行改为就近命中：点行间空白、或滚动/弹簧动画途中，也会跳到最近一行，不再静默无响应。
- 移除包在整块歌词上的 SwiftUI 点击手势，它和渲染器的「点行跳转」抢手势。
- `currentTrack` 改到 `progress`、`lyrics` 之后发布，歌词驱动不会再拿上一首的歌词和进度先装一遍。

## 0.3.94 - 2026-12-06

### Fixed

- The first lyrics document after a track change is installed at the player's target position (0, or the restored point) instead of a hard-coded 0. When a track resumed mid-way, the lyrics used to start from the first line and jump to the real position on the next heartbeat.

---

### 修复

- 切歌后的第一份歌词按播放器的目标进度装载（0 或恢复点），不再硬编码为 0。恢复播放时以前会从第一句开始、下一次心跳才跳到真实位置。

---

## 0.3.93 - 2026-12-06

### Improved

- The now-playing progress bar follows Yingxia's standard player: a 7pt track that thickens to 12pt while dragging, the fill drawn as a rectangle clipped to a capsule (a narrow capsule rendered as a pointed lens), dragging follows the finger's travel instead of jumping to where it landed, and the right side shows the remaining time (-m:ss). Width is unchanged — it still spans the same horizontal margin as before.
- The immersive control bar moves up 12pt to make room for the taller scrubber.

---

### 改进

- 播放页进度条换成 Yingxia 标准播放器的样式：7pt 细条，拖动时变粗到 12pt；填充用矩形裁成胶囊（以前进度很小时会画成两头尖的透镜）；拖动按手指位移走、不跳到落点；右侧改为显示剩余时间（-m:ss）。左右宽度保持不变。
- 沉浸页控制栏整体上移 12pt，给变高的进度条让位。

---

## 0.3.92 - 2026-12-06

### Fixed

- Concurrent resolution removed. It is back to asking one script at a time: a user can import dozens of scripts, and initialising that many JSContexts and firing that many requests at once freezes the phone. Sequential is slower in the worst case but never melts the device.
- Engine warm-up is sequential again for the same reason.

---

### 修复

- 撤回并发取链，改回逐个脚本顺序询问：用户可能导入几十上百个脚本，同时起几十个 JSContext、同时发几十个请求会让手机卡死。顺序最坏情况慢一点，但不会把设备拖垮。
- 引擎预热也改回串行，原因相同。

---

## 0.3.91 - 2026-12-06

### Fixed

- The whole source chain now gets a chance: the per-song budget was a fixed 15 seconds, so one slow script init consumed all of it and the remaining scripts were never asked ("已试 1 次 · 音源响应超时"). The budget now scales with the number of enabled scripts (90s minimum) and only guards against a hang.
- Quality fallback is back within a source: when the preferred quality (e.g. FLAC) returns nothing, the next lower quality is asked once before moving to the next script — at most two requests per source.
- Engines warm up in parallel instead of one by one; four sources used to take 40+ seconds to be ready, so the first tap always waited on the first one.
- Playback info no longer falls back to "Official source" on failure in any path: as long as a script is imported, a failed resolve is labelled as an LX failure.

---

### 修复

- 整条音源链都有机会被问到了：单曲预算原来是固定 15 秒，一个脚本初始化慢一点就把它吃光，后面的脚本一次都没被问到（「已试 1 次 · 音源响应超时」）。现在预算按启用脚本数放大（最低 90 秒），只用来兜底防止无限等待。
- 同一个源内恢复降档：偏好音质（如 FLAC）拿不到时，先降一档再问一次，仍不行才换下一个源——每个源最多两次请求。
- 引擎改为并发预热：四个源串行要四十多秒才全部就绪，第一次点播放永远在等第一个。
- 播放信息在任何失败路径下都不再写成「官方音源」：只要导入过脚本，解析失败一律标注为 LX 失败。

---

## 0.3.90 - 2026-12-06

### Fixed

- Lyrics now follow a track change reliably: the renderer is driven from the always-mounted lyrics column via `@Published` subscriptions (`currentTrack` / `lyrics`) instead of relying on a child view's `onChange`, which SwiftUI could skip while the page was re-laying out. The previous track's lines are cleared the moment the track changes.
- The spring scroll no longer stops working intermittently: clearing a document used to call `releaseRenderingResources()`, which also invalidated the display link; repeated track switches could leave it off. `clear()` already drops groups, caches and layout state, so the extra teardown is gone.

---

### 修复

- 歌词现在稳定跟随切歌：驱动放在常驻的歌词列上，直接订阅 `currentTrack` / `lyrics`，不再依赖子视图的 `onChange`（页面重排时 SwiftUI 可能跳过它）。切歌瞬间清掉上一首的图层。
- 弹簧滚动不再偶发失效：清理文档时原本会调 `releaseRenderingResources()`，它连 displayLink 一起 invalidate，连续切歌可能让它停在关闭状态。`clear()` 本身已经清掉图形组、缓存和布局状态，多余的 teardown 去掉。

---

## 0.3.89 - 2026-12-06

### Fixed

- The previous track's lyrics now disappear the moment you switch: `clear()` only empties the document and never rendered on its own, so the old lines stayed on screen until the next song's lyrics arrived.
- New lyrics are no longer installed at the previous track's playback position. After a switch the first document always starts at 0, which also restores the entry animation — lines rise from below instead of appearing already scrolled.

---

### 修复

- 切歌瞬间上一首歌词就会消失：`clear()` 只把文档置空、不会自己重绘，旧歌词会一直留在屏幕上，直到下一首歌词装进来。
- 新歌词不再被装到上一首的播放位置上。切歌后的第一份文档一律从 0 开始装载，顺带恢复入场动画——歌词从下方升起来，而不是直接出现在已经滚动过的位置。

---

## 0.3.88 - 2026-12-06

### Fixed

- Lyrics now appear right after a track change, without swiping to comments and back. The renderer stays mounted, and installing a new document no longer triggers its own layout pass — the new lines were in place but never drawn. A layout pass is now forced whenever the document changes.
- The artwork shrink no longer leaves a ghost: the lyrics fade in only after the 0.42s artwork animation has finished, instead of overlapping it.

### Improved

- The artwork's shadow no longer animates its blur radius (36↔10), which forced a gaussian recompute every frame; radius stays fixed and only the colour changes. Artwork is composited off-screen so scaling moves a texture.
- The title/artist block is composited into one layer before it slides aside, so the move no longer re-measures and re-renders both text lines every frame.

---

### 修复

- 切歌后歌词立即出现，不用先滑到评论区再滑回来。渲染器常驻之后，install 不会自己触发布局，新歌词装进去了却没画出来；现在文档一变就强制排一次版。
- 封面缩小不再拖鬼影：歌词等 0.42 秒的封面动画完全结束再淡入，不再和它重叠。

### 改进

- 封面阴影不再动画模糊半径（36↔10 每帧都要重算高斯模糊），半径固定、只改颜色；封面先在离屏合成，缩放时只搬纹理。
- 标题/歌手让位前先合成到一层，滑动时不再每帧重新测量、重绘两行文字。

---

## 0.3.87 - 2026-12-06

### Improved

- Entering the lyrics page no longer runs two heavy animations at once: the artwork shrinks first (0.42s), then the lyrics fade in 0.34s later. Leaving the page still fades the lyrics out immediately, so returning to the cover stays snappy.

---

### 改进

- 进入歌词页不再让两套动画抢同一帧：封面先缩小（0.42 秒），歌词延迟 0.34 秒再淡入；退出时歌词立即淡出，回到封面的手感不受影响。

---

## 0.3.86 - 2026-12-06

### Fixed

- Switching tracks no longer leaves the lyrics page blank. The Melisma renderer used to be created only when lyrics existed, so it was inserted the instant the new lyrics arrived and installed its document before layout had run — the lines were there but invisible until the player page was closed and reopened. The renderer now stays mounted and is only faded out for the loading/empty states.

---

### 修复

- 切歌后歌词页不再空白。Melisma 渲染器以前只在「有歌词」时才创建，新歌词到达的那一刻才插入视图，`onAppear` 里的文档安装跑在布局完成之前——歌词装进去了却看不见，退出播放页重进才显示。现在渲染器常驻，只在加载中/空态时淡出。

---

## 0.3.85 - 2026-12-06

### Added

- The next track's playback URL is resolved ahead of time at the 6-second mark and kept in memory: URL only, no `AVPlayerItem`, no file. When that track starts, the cached link is used directly, so switching no longer waits for a script round-trip.
- A stale cached link falls back to a normal resolve; the preload yields while the current track is still resolving.

### Removed

- Background audio prefetch: the player no longer downloads upcoming tracks ahead of time. Preload now only resolves the next track's URL and lyrics, so it cannot compete with the song that is playing. Offline caching still fills in while a song actually plays.

---

### 新增

- 第 6 秒提前向 LX 解析下一首的播放直链，只存内存（不建 item、不写文件）。切到那首时直接命中，不再等一次脚本往返。
- 缓存的链接失效会自动回落到正常解析；当前歌正在解析时预加载会让出。

### 移除

- 后台音频预取：不再提前下载后续歌曲。预加载只解析下一首直链和歌词，不会和正在播放的歌抢带宽；离线缓存仍在歌曲实际播放时写入。

---

## 0.3.84 - 2026-12-06

### Fixed

- LX resolution and the player are rolled back to the 0.3.75 baseline. Only the fixes that were proven necessary are kept: one request per script, original URL scheme (no http→https rewrite), no second round, no cross-platform search, no URL preloading, no audio-track probe rewrite.
- The infinite re-source loop is fixed at its source: `handleItemFailure` no longer clears the retry marker, so a song can auto-recover at most once. That loop is what made the source label flash between Official and LX and eventually froze the app.
- A superseded resolution no longer pauses the track you switched to.
- Kept: opening artist/album inside the player's own navigation stack, and the new "Go to album" menu entry.

---

### 修复

- LX 取链和播放器回滚到 0.3.75 基线，只保留被证明必要的修复：每脚本一次请求、保留原始协议（不把 http 改成 https）、不做第二轮、不跨平台、不预解析直链、不改音轨探测。
- 换源死循环从源头修掉：`handleItemFailure` 不再清空重试标记，一首歌最多自动恢复一次。之前正是这个循环让音源标签在官方/LX 之间闪，最后把界面拖死。
- 被取代的解析不会再暂停你切到的那首歌。
- 保留：播放页内打开歌手/专辑，以及新增的「前往专辑」。

---

## 0.3.83 - 2026-12-06

### Added

- The now-playing "more" menu has a new "Go to album" entry that opens the album of the current song. It only shows when the track carries a valid album id.

---

### 新增

- 播放页三点菜单新增「前往专辑」，点击打开当前歌曲所在专辑；歌曲没有有效专辑 id 时不显示该入口。

---

## 0.3.82 - 2026-12-06

### Changed

- On iOS, opening an artist or album from the now-playing page pushes it inside the player's own navigation stack again: the page slides over the player (which looks like the player closed), and Back returns to the player with playback untouched. Pages opened inside that stack keep navigating there instead of jumping to the main window.

---

### 变更

- iOS 播放页点歌手/专辑改回「播放页内 push」：新页面盖在播放页上（看起来像关掉了），返回一步回到播放页，播放不中断；进入后再点别的跳转也留在播放页的导航栈里。

---

## 0.3.81 - 2026-12-06

### Changed

- Resolution follows the 0.3.19 player's model again: each script is asked once, for one quality, and the next script is tried if it fails. The quality ladder, cross-platform search and second round are gone — one song used to fire a dozen requests and exhaust a 50-per-minute source.
- Direct links keep their original scheme. Rewriting `http://` to `https://` broke CDNs that only listen on http, and the script then got blacklisted for it.
- The next track's direct link is resolved ahead of time (URL only — no item, no playback state) and reused when the track starts, so switching songs no longer waits for a script round-trip.

---

### 变更

- 取链改回 0.3.19 播放器的模型：每个脚本只问一次、只问一个档位，不行就换下一个脚本。去掉了音质阶梯、跨平台搜索和第二轮——之前一首歌能打十几次请求，把「50 次/60 秒」的源直接打满。
- 直链保留原始协议。把 `http://` 改写成 `https://` 会让只监听 http 的 CDN 直接连不上，随后脚本还会因此被拉黑。
- 下一首的直链提前解析好（只存 URL，不建 item、不改播放状态），切歌时直接复用，不再等一次脚本往返。

---

## 0.3.80 - 2026-12-06

### Fixed

- A failed LX URL can no longer loop forever: auto-recovery is now a per-song counter capped at two attempts (one CDN failover, one script switch) instead of a generation flag that the script-switch path kept clearing. That loop is what made the source label flip between "Official" and "LX" and eventually froze the app.
- Audio-track probing now really honours its 2-second timeout: the old task group waited on the non-cancellable `asset.tracks` call, so a stuck loader could hang playback and the UI. The probe now races a timer and calls `cancelLoading` when it expires.

---

### 修复

- LX 地址播放失败不会再无限循环：自动恢复改为每首歌最多两次（一次换 CDN、一次换脚本），不再用会被换源分支清空的重试标记。之前正是这个循环让音源标签在「官方音源」和「LX 音源」之间来回闪，最后把软件拖死。
- 音轨探测现在真的会在 2 秒后放弃：旧实现用 task group，退出时要等不可取消的 `asset.tracks`，loader 一卡就把播放和界面一起挂住；改成超时竞争，到点 `cancelLoading` 并返回。

---

## 0.3.79 - 2026-12-06

### Fixed

- A rate-limited source is retried automatically after 2–6 seconds (jittered, like LX-Y's delay-retry) instead of failing the song outright; only a second rate-limit response puts it on cooldown, and the status is shown while waiting.
- The second resolution round only revisits scripts whose engine failed to load, and waits 2 seconds first. Scripts that already answered "no URL" are not asked again, so one song can no longer burn a dozen requests.
- Cross-platform fallback (QQ / Kugou) only asks the lowest quality, since the goal there is playback, not fidelity.

---

### 修复

- 被限流的源会在 2–6 秒（带随机抖动，对齐 LX-Y 的 delay-retry）后自动重试，不再直接判这首歌失败；只有第二次仍限流才进入冷却，等待期间会显示提示。
- 第二轮只重试「引擎没加载起来」的脚本，并且先等 2 秒；已经明确回答「没有地址」的脚本不再重复询问，一首歌不会再烧掉十几次请求。
- 跨平台换源（QQ / 酷狗）只问最低档——那里的目标是能播，不是音质。

---

## 0.3.78 - 2026-12-06

### Fixed

- Fast track skipping no longer stops the song you land on: a superseded resolution checks the generation before reporting failure, so the previous track's cancelled/timeout path can no longer pause the new one or clear its state.
- Cancelled resolutions stop at the next await instead of walking the remaining qualities, cross-platform refs and the second round — every skipped track used to keep spending script requests.

---

### 修复

- 连续切歌后停下的那一首不会再被「上一首的失败」停掉：被取代的解析任务在报失败前先核对 generation，不再暂停新歌或清空它的状态。
- 已取消的解析在下一个 await 就收手，不再继续试剩下的档位、跨平台和第二轮——以前每切一首，旧任务都还在继续消耗脚本请求。

---

## 0.3.77 - 2026-12-06

### Fixed

- Rate-limited sources no longer snowball: a script that answers "too many requests" stops the whole resolution for that song — no next quality, no cross-platform search, no second round — and the source goes on an 8-second cooldown so the next tap does not hit the same wall.
- One song now asks at most two qualities per platform (preferred + 128k fallback) instead of walking the full four-step ladder; twelve requests for a single song used to eat a quarter of a 50-per-minute quota.
- Rate-limit failures report "source rate-limited, try again in a few seconds" instead of "all sources unavailable".

---

### 修复

- 限流不再雪崩：脚本明确回「请求过于频繁」时，立即停止这首歌的所有重试（不再试下一档、不跨平台、不进第二轮），并把该源冷却 8 秒，下一次点播放不会立刻再撞同一堵墙。
- 一首歌在每个平台最多只问两档（偏好 + 128k 兜底），不再把 flac/320k/192k/128k 四档全打一遍——之前一首歌 12 次请求就吃掉「50 次/60 秒」额度的近四分之一。
- 限流的报错改成「音源限流，请稍等几秒再试」，不再写成「所有音源均不可用」。

---

## 0.3.76 - 2026-12-06

### Fixed

- "All sources unavailable (0 attempts)" can no longer appear: the quality candidate list never comes back empty. A script that declares qualities in uppercase or in non-standard names used to produce zero requests; declarations are lowercased before matching and, when nothing matches, the preferred quality is asked once instead of returning an empty list.
- Script load failures now count as attempts, so an init timeout reports its real reason instead of "0 attempts".
- The exclusion set is cleared when it covers every script, and a failed song resets its own blacklist, so tapping play is a clean retry instead of staying dead until the app is force-quit.
- Discarded engines are shut down before the second resolution round; leaked pumps, timers and requests used to pile up after repeated failures.
- Encrypted containers (kgm / mflac / mgg / ncm …) are rejected while resolving; AVPlayer cannot decode them, and the script used to be blacklisted for the failure.
- Playback info no longer says "Official source" when every LX script failed; it now states that the imported scripts were asked and none returned a playable address.

---

### 修复

- 「所有音源均不可用（已试 0 次）」不会再出现：音质候选列表不会再被算成空。脚本把音质写成大写或用非标准名称时，以前一次请求都不发；现在声明先转小写匹配，实在匹配不上就按偏好问一次，而不是返回空列表。
- 脚本初始化失败也计入尝试次数，超时会显示真实原因，不再是「0 次」。
- 排除集覆盖全部脚本时清空重试，单曲失败后也会重置自己的黑名单——点一次播放就是一次干净重试，不用杀掉进程。
- 第二轮重来前会 shutdown 被丢弃的引擎；以前只 removeAll，泵、定时器和请求会越积越多。
- 加密容器（kgm / mflac / mgg / ncm…）在取链层就判为无效地址；AVPlayer 解不了，以前还会因此把脚本拉黑。
- LX 脚本全部失败时，播放信息不再写「官方音源」，改为「已询问导入的脚本，没有一个返回可播放的地址」。

---

## 0.3.75 - 2026-12-06

### Fixed

- LX 音源恢复可用：微任务泵照 WellMusic 的后台队列模型重做——JS 运行时、泵、脚本回调全部收敛在专用串行队列（userInitiated QoS），泵 60ms、原生回调同步分发，不再有任何主线程脚本执行或 actor 跳转。取链恢复，「已试 0 次」消失，预加载下一首也不再占用主线程。
- 保留全部取参修复：`info.quality` 双传、请求音质写入 `musicInfo.types`/`_types`、纯歌曲 id、脚本初始化重复平台保留最后一次声明。

### 说明

- 0.3.73/0.3.74 的「已试 0 次 · 切歌失败」是闪退隔离的代价（LX 回退 0.3.67 无泵）；本版用 WellMusic 验证过的线程模型恢复取链。若个别歌曲仍取链失败，报错会带上脚本的真实原因（不再是 0 次）。

---

### 修复

- LX 音源恢复可用：微任务泵照 WellMusic 的后台队列模型重做——JS 运行时、泵、脚本回调全部收敛在专用串行队列（userInitiated 优先级），泵 60ms、原生回调同步分发，不再有任何主线程脚本执行或 actor 跳转。取链恢复，「已试 0 次」消失，预加载下一首也不再占用主线程。
- 保留全部取参修复：`info.quality` 双传、请求音质写入 `musicInfo.types`/`_types`、纯歌曲 id、脚本初始化重复平台保留最后一次声明。

### 说明

- 0.3.73/0.3.74 的「已试 0 次 · 切歌失败」是闪退隔离的代价（LX 回退 0.3.67 无泵）；本版用 WellMusic 验证过的线程模型恢复取链。若个别歌曲仍取链失败，报错会带上脚本的真实原因（不再是 0 次）。

---

## 0.3.74 - 2026-12-06

### Changed

- iOS song preload starts at the 6-second mark now (was 10s); it still resolves the next track through LX first and then caches the whole file.
- 播放页多名歌手的名字合并成一个入口，点击后弹出选择菜单自己挑歌手主页；单歌手保持直接跳转。

### Removed

- 设置里的「大封面显示歌词」开关整体移除，任何用户一律固定关闭，封面下方不再渲染歌词窗。

### Fixed

- 间奏三个点的滚动位置：间奏时三个点本身对准屏幕焦点带，不再悬在焦点行上方。

---

### 变更

- iOS 歌曲预加载提前到第 6 秒（原第 10 秒）；仍是先向 LX 音源解析下一首、再整首下载进缓存。
- 播放页多名歌手的名字合并成一个入口，点击后弹出选择菜单自己挑歌手主页；单歌手保持直接跳转。

### 移除

- 设置里的「大封面显示歌词」开关整体移除，任何用户一律固定关闭，封面下方不再渲染歌词窗。

### 修复

- 间奏三个点的滚动位置：间奏时三个点本身对准屏幕焦点带，不再悬在焦点行上方。

---

## 0.3.73 - 2026-12-06

### Fixed

- iOS 播放闪退处理：LX 运行时（引擎、preload、两轮取链策略）整体回退到 **0.3.67 已验证稳定的状态**——闪退恰好在 0.3.68 引擎改动（主线程微任务泵 + 脚本桥接调用）首次执行时出现，0.3.67 从未触发；全部歌单与 UI 改动保留不动。
- 保留并继续生效：推荐歌单 iphone 客户端伪装与雷达过滤、SPlayer 七雷达 ID、登录态变化重拉主页、排行榜卡片修复、迷你播放器按钮颜色与防鬼影、音源 URL 导入、间奏三点、iOS 音轨同步加载修复。

### 说明

- 本次回退后 LX 音源回到 0.3.67 的行为（取链会报「已试 0 次」不可用）——这是排查闪退的隔离手段：先把崩溃钉在 0.3.68 的引擎改动上。下一版将照 WellMusic 的后台队列模型重做微任务泵，恢复 LX 取链且不再崩。

---

## 0.3.72 - 2026-12-06

### Fixed

- iOS 播放闪退候选根因修复：the only async AVFoundation bridge on the play path (`AVURLAsset.loadTracks`) is replaced with the synchronous `tracks(withMediaType:)` API. It only ever ran after a successful LX resolve — which is why the crash started exactly when source resolution started succeeding, and why it never fired before 0.3.68. The track lookup keeps its 2-second timeout and degrades to spectrum-less playback when unavailable.

---

### 修复

- iOS 播放闪退候选根因修复：播放路径上唯一的 async AVFoundation 桥接（`AVURLAsset.loadTracks`）换成同步 `tracks(withMediaType:)`。它只在 LX 取链成功后才会执行——这正好解释了为什么 0.3.68 取链开始成功才出现闪退、之前从未触发。音轨查找保留 2 秒超时，取不到时频谱降级、播放不受影响。

---

## 0.3.71 - 2026-12-06

### Fixed

- The LX engine returns to the proven 0.3.68 actor model (the serial-queue rewrite did not fix the LiveContainer crash and risked regressions on macOS), keeping every parameter fix: `info.quality` dual field, the requested quality written into `musicInfo.types`/`_types`, plain song ids, and last-wins handling of duplicate platforms in script init reports.

### Changed

- 雷达歌单 now uses SPlayer's seven current radar playlist ids (私人/会员/时光/乐迷/宝藏/新歌/神秘雷达); the old 华语/欧美/日系 ids are dead and no longer match the official app.

### Improved

- 登录态推荐歌单 filters out 雷达-family playlists the same way SPlayer does, so the personalized row no longer duplicates the radar section.

---

### 修复

- LX 引擎恢复 0.3.68 已验证的 actor 模型（串行队列重写没有修好 LiveContainer 闪退，还可能给 macOS 带回归风险），同时保留全部取参修复：`info.quality` 双传、请求音质写入 `musicInfo.types`/`_types`、纯歌曲 id、脚本初始化上报重复平台时保留最后一次声明。

### 变更

- 雷达歌单换成 SPlayer 的七个现行雷达 ID（私人/会员/时光/乐迷/宝藏/新歌/神秘雷达）；旧的华语/欧美/日系 ID 已失效，内容与官方 App 对不上。

### 改进

- 登录态推荐歌单按 SPlayer 的做法过滤「雷达」类歌单，个性化推荐不再和雷达栏重复。

---

## 0.3.70 - 2026-12-06

### Fixed

- Playback crashed (BRK) the moment a song resolved through LX in LiveContainer: every JS native callback hopped through `Task { @MainActor }`, which is not reliable inside non-standard hosts; the engine now runs everything on its own serial queue with synchronous callback dispatch, mirroring WellMusic's proven model.
- LX sources answered 接口不存在 instead of a link: the request payload only carried `info.type` while LX5 scripts read `info.quality`; both fields are sent now, the requested quality is also written into `musicInfo.types`/`_types` (some scripts filter requests by it), and `musicInfo.id` is the plain song id again (composite ids corrupted the script's API params).
- A bare-domain URL with no audio path (QQ answers restricted tracks with an empty purl and scripts assemble `https://aqqmusic.tc.qq.com/`) was accepted as success and later hit 音频加载超时; such URLs count as failures now and the chain moves on to the next source.
- A repeated platform in a script's init report crashed `Dictionary(uniqueKeysWithValues:)`; duplicates now keep the last declared entry.
- 雷达歌单与个性化推荐请求伪装成了桌面客户端，而网易云按客户端类型下发不同的内容池——these calls now go out disguised as the 网易云 App iphone client (matching the open-source NeteaseCloudMusicApi eapi disguise), so 推荐歌单 / 雷达歌单 match the official app for the same account.
- The home page cached its first load regardless of login state: the session was still restoring when the page first rendered, so the account-level personalized playlists never came in; a login-state change now reloads the page.
- The mini player play/pause icon ghosted on toggle; it uses the immersive page's stacked-opacity swap now.
- 推荐页排行榜 rendered its title without any cards: the shelf sat inside a GeometryReader that collapses to zero height in a vertical ScrollView, so the LazyHStack never appeared; the adaptive card size now comes from a layout-phase geometry callback and is correct on the first frame.

### Improved

- The mini player's previous/next buttons match the pause button color instead of being dimmed.
- Logged-in 推荐歌单 leads with the account-level personalized list (the same one the 网易云 app shows, refreshed daily) and only pads with the globally cached playlist.

---

### 修复

- 在 LiveContainer 里一播歌、向 LX 拉取地址就闪退（BRK）：所有 JS 原生回调都要经过 `Task { @MainActor }` 跳转，这类非标准宿主下并不可靠——引擎改为完全运行在自有串行队列、回调同步分发，照抄 WellMusic 的成熟模型。
- LX 音源不返回链接、报「接口不存在」：请求 payload 只传了 `info.type`，LX5 新脚本读的是 `info.quality`——现在两个字段都传，请求的音质同时写进 `musicInfo.types`/`_types`（部分脚本按它过滤可请求音质），`musicInfo.id` 恢复纯歌曲 id（拼上平台前缀的复合 id 会把脚本的接口参数带坏）。
- 只有域名、没有音频路径的地址（QQ 对受限歌曲返回空 purl，脚本拼出 `https://aqqmusic.tc.qq.com/`）被当成取链成功，播放器随后必然「音频加载超时」——现在按失败处理，继续换源、降级。
- 脚本初始化上报重复平台时 `Dictionary(uniqueKeysWithValues:)` 会闪退——现在重复平台保留最后一次声明。
- 雷达歌单和个性化推荐的请求伪装成了 PC 桌面客户端，网易云按客户端类型下发不同内容池——这些请求改为网易云 App 同款 iphone 客户端伪装（对齐开源 NeteaseCloudMusicApi 的 eapi 伪装），推荐歌单、雷达歌单与官方 App 同账号一致。
- 主页第一次加载就把结果按当时的登录态缓存住：启动时账号还在恢复中，页面按未登录拉完就不再刷新，账号级个性化歌单从此进不来——现在登录态变化会触发重拉。
- 迷你播放器暂停/播放图标切换有残影——改用沉浸页同款的叠放透明度切换。
- 推荐页排行榜只剩标题没有卡片：Shelf 挂在垂直 ScrollView 里高度塌缩成 0 的 GeometryReader 中，LazyHStack 视口为 0 不渲染任何内容；卡片尺寸改由布局阶段的几何回调同步提供，首帧即为正确值。

### 改进

- 迷你播放器的上一首/下一首按钮颜色与暂停按钮一致，不再偏灰。
- 登录态的推荐歌单以账号级个性化推荐（网易云 App 同源、每日轮换）置顶，全局缓存歌单只作补充。

---

## 0.3.68 - 2026-12-06

### Added

- LX 音源 scripts can be imported straight from a link: LX 音源 → 从 URL 导入 pastes a direct `.js` URL and downloads it in place.
- Immersive mode: tapping the large cover opens the lyrics page; tapping the small cover while lyrics or the queue are up returns to the large cover.

### Fixed

- LX custom sources almost never resolved a URL: JavaScriptCore does not run Promise continuations by itself, so every async script handler — init reporting, musicUrl resolving — hung until the timeout, showing 上次播放失败 · 所有音源均不可用（已试 0 次）. The engine now pumps the microtask queue while requests are in flight.
- `lx.utils.zlib` was missing entirely (commented out in the preload), so encrypted sources crashed on their first call. Native inflate/deflate are wired up (sync, Promise, gunzip/gzip aliases).
- RSA signing ignored the padding parameter; `RSA/ECB/OAEPWithSHA1AndMGF1Padding` is honoured now.
- `lx.request` hardened: timeout strings parse instead of falling through, array and base64-binary request bodies are sent, canceled requests deliver a "canceled" response instead of hanging the await, and GBK response bodies decode.
- Quality fallback order is source-first: each script tries the preferred quality once, switching scripts before degrading; only after every script failed does a second round walk the full quality ladder (320k → 128k), and scripts from the first round keep participating.
- The attempt counter now includes script load failures, so a total failure no longer reports 已试 0 次; timeouts relaxed to init 10s, per-request 20s, overall budget 30s.
- The three-dot interlude now plays as the current line: the previous line dims, focus moves beneath the dots, and the dots light up in the active color.

### Improved

- The queue count (N 首) right edge aligns with the system reorder handles.
- 推荐页排行榜卡片 uses the same adaptive size as 新碟上架 instead of a fixed 160pt.

---

### 新增

- 音源支持从链接导入：LX 音源 → 从 URL 导入，粘贴 `.js` 直链即可下载安装，不必先存成文件。
- 沉浸模式：大封面状态下点封面直接进歌词页；歌词 / 队列开着时点左上角小封面回到大封面。

### 修复

- LX 音源几乎都取不到播放地址：JavaScriptCore 的 Promise 回调不会自动执行，脚本所有异步环节（初始化上报、取链）全部挂到超时，界面显示「上次播放失败 · 所有音源均不可用（已试 0 次）」。引擎现在会在请求在途期间持续驱动微任务队列。
- `lx.utils.zlib` 此前整节缺失（preload 里被注释），加密音源一调用就抛错。现已原生实现 inflate/deflate（含同步、Promise、gunzip/gzip 别名）。
- RSA 签名此前忽略 padding 参数；`RSA/ECB/OAEPWithSHA1AndMGF1Padding` 现已支持。
- `lx.request` 加固：timeout 传字符串也能解析、数组与 base64 二进制请求体能发送、取消请求会回投 canceled 而不是让脚本挂死、GBK 响应可解码。
- 取链改为先换源、后降级：每个脚本先只试偏好音质，失败先换下一个脚本；全部脚本的偏好音质都失败后，第二轮才按完整音质阶梯（320k → 128k）降级，第一轮的脚本继续参与。
- 尝试计数把脚本加载失败也算进去，全部失败不再显示「已试 0 次」；超时放宽为初始化 10 秒、单次取链 20 秒、总预算 30 秒。
- 间奏三个点按「正在播放的行」处理：上一句退暗，焦点挪到三个点下方，三个点以激活色亮起。

### 改进

- 播放列表计数（N 首）右缘与系统拖动把手对齐。
- 推荐页排行榜卡片改为与新碟上架同款的自适应尺寸，不再固定 160pt。

## 0.3.67 - 2026-12-06

### Added

- The immersive song list reorders on a long press: lift a row, drag it over another, and the queue follows. Inserted "play next" rows stay pinned at the top.
- Artist and album links on the now-playing page open on top of the player instead of closing it and pushing the page back in the main window.

### Fixed

- Some inactive lyric rows sat a shade whiter than their neighbours and snapped back to the normal tone on the next line change. A blurred row is baked from a bitmap, and the bake used to happen while the row was still fading down — freezing the ink mid-fade. Baking now waits for the fade to settle.
- Removed the explanatory caption under Settings → 启动时自动播放.

### Improved

- The immersive control bar sits 14pt higher, clear of the home indicator.
- The lyrics page fades out higher up, so the last line no longer runs into the control bar.
- The fade at the bottom of the immersive queue list only covers the last stretch; the final row is no longer half eaten.

---

### 新增

- 沉浸模式歌曲列表支持长按拖动排序：按住拖动，拖到哪一行就插到那一行，队列跟着变；插播的「下一首播放」固定在顶部不参与。
- 播放页里点歌手名或专辑，直接在播放页上打开对应页面，关掉就回到播放页，不再退出播放页跑到主窗口里打开。

### 修复

- 非当前歌词偶尔比旁边几行白一点、换句时又突然变回正常色：模糊行是用位图烘焙的，而烘焙以前会发生在一行刚开始落暗的中间态，把当时的墨色整块拍死。现在等暗度收敛后才烘焙。
- 删掉设置页「启动时自动播放」下面那行说明文字。

### 改进

- 沉浸页整条控制栏上移 14pt，不再贴着 Home Indicator。
- 歌词页底部渐隐上移，最后一行不再顶到控制栏边缘。
- 沉浸页歌曲列表底部的渐隐只留最后一小段，最后一首不再被吃掉一大块。

## 0.3.66 - 2026-12-06

### Added

- Settings → 播放 → 启动时自动播放: restores the song and queue from the last session on launch, then asks the source for a fresh playback URL. Off by default.
- Immersive now-playing opens on the large artwork, and Settings → 大封面位置 moves it up or down. The cover no longer accepts vertical drags on the page itself; only horizontal swipes remain (previous / next track).
- Settings → 底部按钮位置: adjusts the row of function buttons (comments, sound effects, spectrum, volume, queue) at the bottom of the immersive page. The scrubber and transport buttons stay put.

### Fixed

- Lyrics no longer fail to scroll to the current line when the now-playing page opens mid-song; the load entrance is skipped when playback is already past the first line.
- Lyric timing drift: `[offset:±ms]` in LRC is parsed again, and lines borrowed from LRC to fill the tail of a YRC sheet are aligned to the YRC timeline before merging.
- A line flashing when it becomes the current line: restoring the live row over the baked bitmap no longer runs through CALayer's implicit fade (the bitmap and the live tree used to cross-fade for 0.25s at every hand-off).
- Search: the scope bar is now the system `.searchScopes` (Liquid Glass capsule on iOS 26) instead of a segmented Picker, the 综合 tab is gone, and the page opens on songs. `Tab.all` and its aggregate loading path stay in the code, just unreachable.

### Improved

- Both landscape lyric styles now share the same MelismaKit panel as portrait, instead of the classic two-column page drawing its own list.
- iPhone now offers only 黑胶 and 沉浸 as now-playing modes; 经典/简洁 duplicated most of the 黑胶 layout.
- The compact cover on the lyrics page is 68pt, and the three feature cards on Home are slightly larger.
- The row of round buttons at the bottom of the immersive page can be nudged up or down from Settings.

---

### 新增

- 设置 → 播放 → 启动时自动播放：启动时恢复上次退出前的歌曲与播放列表，并重新向音源获取播放地址；默认关闭。
- 沉浸播放页改为先显示大封面，位置在设置 → 大封面位置里调；封面本身不再接受上下拖动，只保留左右滑动切歌。
- 设置 → 底部按钮位置：调节的是沉浸页最下面那排功能按钮（评论、音效、频谱、音量、队列），进度条与播放键不动。

### 修复

- 歌曲播到一半再进播放页时，逐行歌词不会滚动到当前句：已在播放中就不再走入场的升起动画，直接定位。
- 歌词时间轴偏移：重新解析 LRC 的 `[offset:±ms]`；用 LRC 补齐 YRC 后半段时，先按相同句子的中位偏差对齐到 YRC 的基准。
- 换句时某一行闪一下：从烘焙位图切回实时图层的那一步不再走 CALayer 的隐式淡入淡出（以前位图和实时层会交叉淡变 0.25 秒）。
- 同一句在歌词里重复出现两次：用 LRC 补 YRC 后半段时先按文字配对，逐字里已有的句子不再补；YRC 行尾声明过长导致后段全被吞掉的问题也一并修了。
- 逐字歌里补进来的整行颜色比旁边深一截：现在按字符铺满时间，和逐字行走同一条渲染路径，同一屏上深浅一致。
- QQ 逐字歌词后半段整段消失，三处一起修：QRC 里只有行级时间、没有逐字元组的行以前会被整行丢掉；歌词里出现没转义的英文引号时，剥壳会从引号处把后面的内容切掉；QRC 尾部确实缺行时，会再取一份行级 LRC 补齐。
- 搜索页改用系统 `.searchScopes`（iOS 26 原生液态玻璃胶囊），不再是自拼的分段控件；去掉「综合」，只留单曲/歌手/专辑/歌单，进来默认单曲。`Tab.all` 与聚合加载代码保留，只是没有入口能切过去。

### 改进

- 两种横屏歌词都改用与竖屏相同的 MelismaKit 面板，经典双栏不再自绘一套列表。
- iPhone 播放页模式只保留黑胶与沉浸，经典/简洁与黑胶版面重复。
- 歌词页左上角封面收到 68pt；首页三张推荐卡片略微放大。
- 沉浸页最下面那排圆形按钮可在设置里整体上下微调。

## 0.3.65 - 2026-12-06

### Fixed

- Translations are back on every line and use the same white ink as the lyric text; brightness follows the line and is capped at 0.3, so an unplayed line's translation can no longer be brighter than its own line, and the blue-grey tint from the previous build is gone.
- The ghost during line changes is gone: a row switching between the live layer tree and its baked blur bitmap no longer cross-fades over 0.2 seconds, which left the old bitmap sliding along with the moving text.
- Line-change frame drops: the display link follows the screen refresh rate again instead of being pinned to 60, which set a minimum of 1 and let the system throttle the motion into visible steps.

### Improved

- The blur bitmap cache keeps a larger budget, so a long lyric sheet re-bakes fewer rows while scrolling and line changes stay smooth.

---

### 修复

- 翻译恢复为每行都显示，颜色回到与正文一致的白色；亮度跟随所在行并封顶 0.3，未播放行的翻译不会再比它自己的原文更亮，上一版的蓝灰色调也一并去掉。
- 换句时的鬼影已修掉：行在实时图层和烘焙模糊位图之间切换时不再做 0.2 秒交叉淡化，那正是旧位图跟着移动文字一起滑动的来源。
- 换句掉帧：显示链路重新跟随屏幕刷新率，不再锁 60 帧（锁帧会把最低帧率写成 1，系统反而把位移压成一段一段）。

### 改进

- 模糊位图缓存预算调大，长歌词滚动时重烘的行数更少，换句更顺。

## 0.3.64 - 2026-12-06

### Fixed

- A line that has not been sung yet no longer carries a white translation. Only the current line shows its translation, and its tone follows the line's own brightness instead of a hard-coded 0.3 white (line-level lyrics used to draw it fully white), so the sheet no longer looks like the next line has already started.
- Cloud-disk songs always play through the official service. Entries from the cloud library are now tagged explicitly, so a song opened there can no longer be mistaken for a catalogue track and sent to an LX script first.
- Downloads ask the LX scripts for a direct URL instead of the official endpoint: VIP tracks the official download API refuses can be saved, and the player recognises the saved file, quality ranking included.
- When NetEase returns no URL, QQ Music and Kugou are searched and the script is called with that platform's own ID, so a track missing from NetEase still has a source.
- Non-cloud tracks no longer fall back to the official source: a VIP song no longer turns into a 30-second preview or a "VIP required" toast while an LX source is configured. A failure stops on the current track and shows the script's reason instead of skipping five songs.
- Word-timed lyrics no longer stop halfway: lines that only exist in the plain LRC are appended to the word-timed sheet, with a duplicate guard.
- Lyrics loading has a ten-second cap, an explicit "no lyrics" state and a retry button; switching tracks inside the lyrics page no longer leaves it spinning until you leave and reopen it.
- Lyrics rendering is capped at 60 fps, keeps a larger bake cache and skips blur during the page entrance, so line changes and the push-in transition no longer stutter or leave a ghost.
- LX script engines are warmed up after launch, so the first song does not wait for the script to initialise.
- Cross-platform lyric matching accepts more candidates (0.34 line similarity, 0.30 coverage), so QQ/Kugou sheets are no longer rejected wholesale and every match does not fall back to NetEase.

---

### 修复

- 还没唱到的行不再顶着一条白色的翻译。翻译只在当前行显示，亮度跟随所在行，而不是固定 0.3 的白（行级歌词以前甚至按全白画），歌词页不会再看起来像下一句已经开始了。
- 云盘歌曲固定走官方音源。云盘列表里的条目现在会显式打标，从云盘点开的歌不会被当成曲库歌曲先送去问 LX 脚本。
- 下载改为向 LX 脚本要直链，而不是走官方下载接口：官方接口拒绝的会员歌也能下载，下载完成后播放器能识别这份文件，音质排序也正常。
- 网易云拿不到地址时会去搜 QQ 音乐和酷狗，用对应平台的主键再问脚本，网易云没有的歌也有来源。
- 非云盘歌曲不再回退官方音源：配了 LX 音源时，会员歌不会再变成 30 秒试听或「VIP 歌曲」提示；失败会停在当前歌并显示脚本给的原因，不再连跳五首。
- 逐字歌词不再只显示前半段：只存在于普通 LRC 里的行会补进逐字歌词，并做了去重。
- 歌词加载加了十秒上限、「暂无歌词」空态和重试按钮；在歌词页切歌后不会再一直转圈，必须退出重进才出来。
- 歌词渲染锁 60 帧、加大烘焙缓存、进场时暂缓模糊，换句和从底部推入的转场不再卡顿或出现鬼影。
- App 启动后会预热 LX 脚本引擎，第一首歌不用再等脚本初始化。
- 跨平台歌词匹配放宽了候选门槛（整行相似度 0.34、覆盖率 0.30），QQ / 酷狗歌词不会被整批拒绝，智能匹配不再总是落回网易云。

## 0.3.63 - 2026-12-05

### Fixed

- Lossless and Hi-Res tracks no longer drift out of sync with their lyrics. AVFoundation treats a streamed FLAC's duration as an estimate, so a time-based seek landed on the wrong byte while `currentTime()` still reported the target second — resuming a song or dragging the progress bar put the whole lyric sheet behind the vocal. FLAC assets now load with precise duration and timing; MP3/AAC keep the fast path.
- Line-level lyrics no longer flash on and then dim again, and short non-current lines are no longer rendered solid white. A plain `lrc` now goes through the renderer's line-timing channel with its word spanning the whole line, instead of a 50 ms atom plus discrete highlighting.
- Kugou lyric search picks the candidate whose duration matches the track instead of the first result, and prefers a KRC candidate, so a Live or cover entry no longer displaces the real lyric sheet.
- Kugou and QQ Music are no longer skipped just because NetEase already had a word-timed sheet: that shortcut now only applies when NetEase is the first source in your priority list. Default order is QQ Music → Kugou → NetEase, so the word-timed sheet actually reaches the screen instead of NetEase's line-level one.
- "Preload next track" moved from the storage page to Settings → Playback, where the rest of the playback options live.
- Rapid track skipping no longer kills playback. Every skip started a new source resolve without cancelling the previous one, so four skips meant four resolves queued on the same script engine and the newest song starved behind them at 0:00. The previous resolve is now cancelled on every track change. After five consecutive failures the player clears the item and pauses honestly instead of showing a pause button over silence.
- Downloads fall back down the quality ladder instead of failing outright: if the preferred level has no URL (membership expired, the track simply has no lossless copy), the next lower level is tried before giving up. The download endpoint also gets the same web-API fallback the playback path already had, so a failing encrypted request no longer means "nothing downloads".
- A line that has just been replaced no longer flashes bright: the renderer's catch-up sweep window is capped at a few frames.
- Searching: the category picker is pinned under the search field and, on iOS 26, drawn as Liquid Glass instead of scrolling away with the results.
- The immersive landscape player now uses the same lyric surface as portrait (smaller type) instead of its own karaoke renderer, so both orientations look and scroll the same.
- Lyrics appearance and lyric matching moved into Settings → Appearance; the stock explanations under quality and preload are gone.
- Update checks point at this repository: Sparkle feed, GitHub release lookup and the AltStore source default.
- The immersive control bar sits 8 pt lower, and the elapsed/total labels under the scrubber are 1 pt larger.

---

### 修复

- 无损与 Hi-Res 歌曲的歌词不再和人声错开。AVFoundation 对流式 FLAC 只按估算时长处理：按秒 seek 会落到错误的字节位置，`currentTime()` 却仍报目标秒数，于是恢复播放进度或拖动进度条之后整首歌的歌词都落后于人声；FLAC 资源现在以精确时长与时序装载，MP3/AAC 仍走原来的快速路径。
- 逐行歌词不再「亮一下又暗回去」，几个字的非当前行也不会整行纯白；普通 `lrc` 改走渲染器的行时间通道，整行一个词覆盖到行尾，不再压成 50 ms 的单字再叠离散高亮。
- 酷狗歌词按歌曲时长挑选候选而不是直接取第一条，并优先 KRC，Live/翻唱条目不会再顶掉真正的歌词。
- QQ / 酷狗不会再因为「网易云已经有逐字词」被整段跳过：那条捷径现在只在网易云是你优先级第一位时才生效。默认顺序改为 QQ 音乐 → 酷狗 → 网易云，逐字词才真的会上屏，而不是永远卡在网易云的整行词上。
- 「预加载下一首」从存储页移到「设置 → 播放」，和其余播放选项放在一起。
- 连续切歌不会再让播放卡死。以前每次切歌都会新开一个取地址任务却不取消上一个，连切四首就是四份解析挤在同一个脚本引擎上，最新的那首排在最后，界面停在 0:00。现在切歌一律取消上一份解析；连着五首都失败时清空播放项并老实地暂停，而不是顶着暂停键放无声。
- 下载失败会逐档降质重试而不是直接报错：偏好音质拿不到地址（会员过期、这首本来就没有无损）时往下退一档再试。下载接口也补上了播放链路早就有的网页接口兜底，加密通道被风控时不再「一首也下不了」。
- 刚被换下的那一行不再闪一下亮：补扫窗口压到几帧。
- 搜索页的分类分段控制固定在搜索框下方，iOS 26 上用液态玻璃渲染，不再跟着结果列表一起滚走。
- 沉浸模式横屏改用和竖屏同一套歌词面板（字号收小），不再是另一套自绘的 KTV 行。
- 「歌词页调整」「歌词匹配」移入「设置 → 外观」；音质与预加载下面的说明文字去掉。
- 更新检查指向本仓库：Sparkle 源、GitHub release 查询、AltStore 源默认值。
- 沉浸页控制栏整体下移 8pt，进度条两侧的时长字号加大 1pt。

## 0.3.62 - 2026-12-05

### Added

- "Preload next track" in storage settings: ten seconds into a song the next track's audio starts caching, fifteen seconds in its lyrics are resolved as well, so switching tracks is instant. On by default.

### Fixed

- Line-level lyrics now light up as a whole line the moment it starts. They were being handed to the renderer as a single 50 ms word, so a plain `lrc` was wiped across in a few frames — looking like fast word-by-word karaoke running ahead of the vocal. Plain `lrc` uses discrete highlighting now; only real `yrc`/`qrc`/`krc` lyrics keep the smooth sweep.
- A platform `yrc` field that is non-empty but carries only line timings no longer counts as verbatim. It was making the resolver skip QQ Music and Kugou entirely (it believed NetEase already had word timings) while the source badge still claimed "逐字" over a plain line-level sheet.
- QQ Music replies wrapped in `<QrcInfos>` that only contain line-level LRC are now parsed as LRC instead of being dropped.
- Soundtrack titles such as "Self Love (Spider-Man: Across the Spider-Verse)" now match their plain album title: a candidate whose name starts with the track name is accepted even when the length ratio is low.
- Cross-platform verification is less strict again — 45% of lines, 0.42 line similarity, 10 s cap — so more QQ/Kugou verbatim sheets pass, while a genuinely re-edited version is still rejected.
- QQ Music and Kugou are searched in parallel again; the actor was serialising the two network calls.
- If "title + artist" returns nothing (different artist spelling, feat. credits), the search falls back to the title alone before giving up.

---

### 新增

- 存储设置新增「预加载下一首」：播到第 10 秒开始缓存下一首音频，第 15 秒把下一首歌词也取好，切歌不用等；默认开启。

### 修复

- 整行歌词改为到点整行点亮。之前把整行当成一个 50 ms 的词交给渲染器，普通 `lrc` 会在几帧内从左边扫到右边——看起来像飞快逐字，和人声对不上。现在纯行级歌词用离散高亮，只有真正带逐字时间（`yrc`/`qrc`/`krc`）的歌词才保留平滑扫光。
- 平台返回的 `yrc` 字段非空、但里面只有行时间时，不再算作逐字。之前这种情况会让解析器以为网易云已经有逐字，直接跳过 QQ / 酷狗的逐字搜索，角标却还显示「逐字」。
- QQ 音乐返回的 `<QrcInfos>` 里若只是行级 LRC，现在会按 LRC 解析，不再整份丢掉。
- 「Self Love (Spider-Man: Across the Spider-Verse)」这类原声带长标题现在能匹配上：候选歌名以歌曲名开头就算同一首，不再被长度比卡掉。
- 跨平台版本校验重新放宽到 45% 行命中、单行相似度 0.42、整体平移 10 秒，让更多 QQ / 酷狗逐字歌词能通过，同时仍拒绝真正剪过的版本。
- QQ 与酷狗恢复并行搜索；之前 actor 把两个网络请求排成了一前一后。
- 「歌名 + 歌手」搜不到时（歌手写法不同、带 feat. 等）再退回纯歌名搜一次，不再整首匹配不到。

## 0.3.61 - 2026-12-05

### Fixed

- Verbatim (`qrc`/`krc`) lines no longer lose their first word: the text that precedes the first timing tuple belongs to the first word, so lines read "Oh my she's a long way…" instead of "my she's a long way…".
- Credit lines at the top and bottom of a lyric sheet ("Lyrics by：", "Composed by：", "作词：", "编曲：", "出品：") are stripped with SPlayer's rules and keyword list, so a song no longer opens on a production credit.
- Cross-platform lyrics now have to match the album version much more strictly: at least 55% of the lines must line up, the timing offsets must be consistent, and the overall shift is capped at 6 seconds. A differently edited version (longer intro, extra verse) is rejected instead of being shifted into the wrong place.
- The bottom row of the immersive control bar sits lower, and the "move down" range now allows more room.

### 修复

- 逐字歌词（`qrc`/`krc`）不再吞掉每行的第一个字：第一个时间标签前面的文字属于第一个字，现在会念成「Oh my she's a long way…」而不是「my she's a long way…」。
- 歌词头尾的制作名单（「作词：」「编曲：」「出品：」「Lyrics by：」等）按 SPlayer 的规则和关键词表清掉，不会一打开就先看到制作信息。
- 跨平台歌词的版本校验收紧：至少 55% 的行要对上、时间差要集中、整体平移不超过 6 秒。剪过的版本（前奏更长、多一段）直接拒绝，不再硬平移成错位。
- 沉浸页控制栏最下面一排按钮往下放了一些，「下移」的调节范围也放宽了。

## 0.3.60 - 2026-12-05

### Added

- Swipe the big artwork on the immersive now-playing page (iOS) left or right to skip to the next or previous track: the artwork follows the finger, a drag past roughly a fifth of its width switches tracks, and a shorter one springs back. Vertical drags are still left to the page.

### Fixed

- Line-level lyrics no longer get a fake word-by-word wipe: the whole line lights up at once at its timestamp. Only songs that actually ship verbatim (`yrc`/`qrc`/`krc`) timings keep the karaoke sweep, so ordinary `lrc` no longer drifts away from the vocal.
- QQ Music returns `//` or `—` as the "translation" of lines it has none for; those placeholders are now dropped instead of showing as a stray slash line under the lyrics.
- The translation line is dimmer than the original lyric, so the two no longer look like the same layer.
- The artwork page keeps the cover centred instead of leaving a large empty block under it when the compact lyrics are hidden.
- The immersive control bar stays above the home indicator, and a previously saved "move down" offset is clamped so the last row can no longer be pushed off screen.

### Removed

- AMLL TTML lyrics are removed completely: no more TTML fetching, parsing, source ranking or "AMLL TTML 歌词" switch. Lyrics come only from NetEase, QQ Music and Kugou again.

---

### 新增

- 沉浸页大封面支持左右滑动切歌（iOS）：拖动时封面跟着手指走，滑过约五分之一宽度就切到下一首或上一首，没滑够自动弹回；上下滑仍交给页面本身。

### 修复

- 整行歌词不再假装逐字：到点整行一起点亮，只有真正带逐字时间轴（`yrc`/`qrc`/`krc`）的歌才保留扫光效果，普通 `lrc` 不会再和人声对不上。
- QQ 音乐对没有翻译的行会返回 `//`、`—` 这类占位符，现在直接丢掉，歌词下面不再多出一行斜杠。
- 翻译比正文暗一档，不再和原文一样白。
- 隐去小歌词时，沉浸页不再在封面下面留一大块空白，封面改为居中排布。
- 沉浸页控制栏让出 Home Indicator 的高度；之前存过「下移」的值会被收回到安全范围，最下面一排按钮不会再被推出屏幕。

### 移除

- 彻底移除 AMLL TTML 歌词：不再抓取、解析、参与排序，设置里也去掉了「AMLL TTML 歌词」开关，歌词只来自网易云、QQ 音乐和酷狗。

## 0.3.58 - 2026-12-05

### Added

- Smart lyric matching ported from splayer-next: when NetEase only returns line-level `lrc`, the player searches QQ Music and Kugou for the same song, scores every candidate by title, artist, album and duration, verifies the winning lyric line by line against the NetEase version, and only then replaces it (whole-lyric time shifts up to 10 s are corrected automatically).
- Word-by-word lyrics from all three services are decoded natively: NetEase `yrc`, QQ `qrc` (QQ's bit-reversed 3DES + zlib) and Kugou `krc` (XOR + zlib). Verbatim lyrics win over line-level ones by default.
- AMLL TTML lyrics: when enabled (default), the player fetches the matching TTML entry by NetEase id (falling back to a title/artist search), parses its per-syllable timing and inline translations, verifies it against the platform version, and prefers it over `yrc`/`qrc`/`krc`.
- New Settings → 歌词匹配 page: master switch, prefer-verbatim switch, AMLL TTML switch, platform order and a "show lyric source" switch.
- The current lyric's real platform is shown as a small badge on the lyrics page and as a row in playback info, including whether it is word-timed and how much it was shifted.

### Fixed

- The format row no longer trusts the CDN `Content-Type`: the container is sniffed from the file header, so a FLAC served as `audio/mpeg` is reported as FLAC instead of contradicting a "lossless · FLAC" quality row. A genuinely lossy file labelled lossless is downgraded to its real tier.

### Improved

- The lyrics-page adjustment preview no longer shows made-up sample lyrics; with nothing playing it stays empty instead of displaying placeholder lines.

---

### 新增

- 搬运 splayer-next 的智能匹配歌词：网易云只返回整行 `lrc` 时，自动去 QQ 音乐、酷狗搜同一首，按歌名、歌手、专辑、时长给候选打分，再逐行与网易云版本比对，确认是同一版本才替换（整体时间差 10 秒内自动校正）。
- 三个平台的逐字歌词都做了原生解码：网易云 `yrc`、QQ `qrc`（QQ 特有的位序 3DES + zlib）、酷狗 `krc`（异或 + zlib）。默认逐字优先。
- 接入 AMLL TTML 歌词：开启时（默认开）按网易云 id 取对应 TTML（未命中再按歌名搜索），解析逐字时间轴和内嵌翻译，校验版本后优先于 `yrc`/`qrc`/`krc` 使用。
- 设置新增「歌词匹配」页：总开关、优先逐字、AMLL TTML、平台顺序、显示歌词来源。
- 歌词页右上角显示当前歌词真实来自哪个平台（以及是否逐字）；播放信息里也增加「歌词来源」一行。

### 修复

- 格式不再相信 CDN 的 `Content-Type`，改为读文件头判断容器：FLAC 被服务器写成 `audio/mpeg` 时仍显示 FLAC，不再和「无损 · FLAC」自相矛盾；真的有损却标无损的文件会按实际档位降回来。

### 改进

- 歌词页调整的预览不再放示例歌词；没有在播放时留空，不再显示「夜色渐浓」这类假歌词。

## 0.3.54 - 2026-12-05

### Fixed

- Only songs that actually ship verbatim (`yrc`) lyrics get word-by-word karaoke. Ordinary `lrc` lines are no longer given guessed per-character timings, which made every song look word-timed and drift away from the vocal; they highlight as whole lines.
- Official-source fallback is no longer silent: non-cloud songs must go through LX, so when every script fails the source card now says "official fallback" with the failure reason, and the quality is inferred from the stream bitrate instead of showing "unknown".
- Cloud detection now follows the track itself (`isCloud`) instead of the page playback started from, so a cloud file played from a playlist also stays on the official route.

### Improved

- The immersive three-dot menu now moves the control bar up or down (a live slider, 0 = default), instead of scaling its height; the bar keeps its size and only changes position.
- Hiding the large-artwork lyrics only skips rendering that block. The artwork, the spacing and the control bar stay exactly where they were instead of re-flowing.

---

### 修复

- 只有平台真的给了逐字歌词（`yrc`）的歌才做逐字卡拉OK。普通 `lrc` 不再按字数摊派时间——之前所有歌都像逐字，还会和人声越走越偏；现在整行高亮。
- 回退官方不再悄悄发生：非云盘歌曲必须走 LX，脚本全失败时「当前播放」会写「官方兜底」并给出失败原因，音质也改用码率反推，不再显示「未知」。
- 云盘判定改看歌曲本身（`isCloud`），不再看播放队列从哪进来，从歌单里点开的云盘文件也留在官方线路。

### 改进

- 沉浸页三点菜单里的「控制栏高度」改成「控制栏位置」：滑块实时上下移动，0 为默认贴底，高度和字号都不变。
- 隐藏大封面歌词只跳过那一块的渲染，封面、间距和控制栏位置保持原样，不再重排版面。

## 0.3.53 - 2026-12-05

### Fixed

- The lyrics-page preview no longer stacks lines on top of each other: lines sit in a real vertical stack with per-line spacing, long lines wrap instead of being clipped, and the focus line stays at 40% of the page.
- Preview font weight now uses the same CSS mapping as the lyrics page (`fontWeight * 500 + 400`), and the weight readout follows it.

---

### 修复

- 歌词页调整的预览不再把歌词叠在一起：改为真实纵向排布、长句正常换行，焦点行保持在页面 40% 位置。
- 预览字重改用与播放页一致的 CSS 权重映射（`fontWeight * 500 + 400`），读数同步调整。

## 0.3.52 - 2026-12-05

### Added

- The immersive page's "more" menu has a control-bar height picker (75%–160%): only vertical spacing and the transport buttons' touch height scale, glyphs keep their size.
- The lyrics window under the expanded artwork can be hidden from the same menu or Settings; the artwork grows into the freed height.
- Settings has a global "Show VIP badge" switch. Turning it off hides every VIP tag without changing playability.

### Fixed

- 0.3.51 did not compile on either platform: `JSValue` has no `isFunction`, and the response payload mixed `String?` with `NSNull`. Both are fixed.

---

### 新增

- 沉浸页「更多」菜单新增控制栏高度档位（75%–160%），只拉伸纵向间距和播放键的触控高度，图标大小不变。
- 大封面下方的歌词窗可在同一菜单或设置里隐藏，封面会放大占满空出来的高度。
- 设置新增「显示 VIP 标识」全局开关，关闭后所有 VIP 角标都不再显示，不影响可播性判断。

### 修复

- 0.3.51 双端都没编过：`JSValue` 没有 `isFunction`，响应回调里 `String?` 与 `NSNull` 混用；两处已修。

## 0.3.51 - 2026-12-05

### Fixed

- Custom sources now run on LX Music's official `user-api-preload.js` instead of a hand-written `lx` object: `lx` is frozen like upstream, `Function.prototype.toString` is disguised, `eval` / `Function` are disabled, `lx.request` parses bodies the same way, and `utils.crypto` / `utils.buffer` return the same types. Scripts that refused to initialise on an "unknown environment" now load.

---

### 修复

- 自定义音源改用 LX Music 官方的 `user-api-preload.js` 运行，不再自己拼一个 `lx` 对象：`lx` 与上游一样被冻结、`Function.prototype.toString` 做了伪装、`eval` / `Function` 被禁用，`lx.request` 的响应体解析、`utils.crypto` / `utils.buffer` 的返回类型也与官方一致。之前判定「环境异常」而拒绝初始化的脚本现在能正常加载。

## 0.3.50 - 2026-12-05

### Added

- The lyrics side-position setting is back: negative values slide the whole full-page lyric block left (without narrowing the lines), positive values narrow both sides. It only affects the full-page lyrics and never the lyrics window under the expanded artwork.

---

### 新增

- 「左右位置」恢复：负值把整页歌词整块往左推（不压行宽），正值两侧一起收窄；只作用于整页歌词，大封面下方那块歌词窗不受影响。

## 0.3.49 - 2026-12-05

### Fixed

- LX scripts that fetch a token at startup can now finish initialising: requests get the same default browser UA and `Accept` header as LX, ECB and RSA encryption use the same no-padding modes, binary request bodies and `arraybuffer` responses are passed through, and the runtime now provides `TextEncoder`, `TextDecoder`, `Headers`, `URLSearchParams`, `AbortController`, `queueMicrotask` and `performance`.
- The lyrics window under the expanded artwork is back to its original 17 pt and no longer follows the lyrics-page font size or weight, so enlarging the page does not push the transport controls off-screen.

### Changed

- Removed the lyrics side-position setting and all of its code.
- The lyrics-page preview is a whole page now and can be opened full screen; sliders change it live.

---

### 修复

- 初始化时要先取 token 的 LX 脚本现在能正常完成：请求会带上和 LX 一样的浏览器 UA 与 `Accept`，AES-ECB / RSA 改为无填充模式，支持二进制请求体和 `arraybuffer` 响应，运行时补齐 `TextEncoder`、`TextDecoder`、`Headers`、`URLSearchParams`、`AbortController`、`queueMicrotask`、`performance`。
- 大封面下方的歌词恢复原来的 17pt，不再跟随「歌词页调整」的字号和字重，调大整页歌词不会再把控制栏挤走。

### 变更

- 删除歌词左右位置设置及其全部代码。
- 「歌词页调整」的预览改成一整页，可全屏查看，拖动滑杆实时变化。

## 0.3.48 - 2026-12-05

### Fixed

- The lyrics window under the expanded artwork no longer follows the lyrics-page settings; its font size, weight and side inset stay fixed, so tuning the full page does not squeeze or shift the lines beside the cover.

---

### 修复

- 大封面下方那块歌词窗不再跟随「歌词页调整」的字号、字重和左右留白，保持固定外观；调整整页歌词不会再把它挤变形或推向一边。

## 0.3.47 - 2026-12-05

### Added

- The lyrics-page settings preview is now a whole lyrics page (header, lyrics, transport bar) scaled from the real layout, so font size, weight and side position match what the immersive page renders.

### Fixed

- LX sources initialise correctly: `lx.env` is the string `mobile`, `lx.request` bodies are JSON-decoded like LX does, and scripts get a `console`; scripts that used to time out without sending `inited` now report their sources.
- LX init failures now surface the script's own console error instead of only "timed out".
- Playing through an LX script now shows the switch and quality-drop toast, and the playback info falls back to the requested level when the official API omits `level`.
- "Detecting…" in the playback info can no longer stick forever: probing has a hard deadline.
- The side-position setting can go negative so the lyrics move further left, and the gap is applied asymmetrically instead of only narrowing the column.
- Removed the explanatory captions from the LX source page, the lyrics-page settings and the playback info.

### Improved

- Lyrics line spacing in the preview follows the font size, and the focus line sits at the same 40% height as the immersive page.

---

### 新增

- 「歌词页调整」的预览改成一整页歌词页（顶栏、歌词、控制条），按真实版式等比缩放，字号、字重、左右位置与沉浸页一致。

### 修复

- LX 音源初始化恢复正常：`lx.env` 改为字符串 `mobile`，`lx.request` 的响应体按 LX 的规则自动解析 JSON，并补上 `console`；之前一直「没有上报 inited」的脚本现在能正常声明音源。
- LX 初始化失败时会带上脚本自己打印的错误，不再只有一句「初始化超时」。
- 走 LX 脚本播放时会弹出换源与降质提示；官方接口不返回 `level` 时，实际音质回填为请求的档位。
- 播放信息里的「探测中…」不会再卡住，探测有硬性超时。
- 左右位置可以调到负值，歌词会真正往左移，且留白按左右不对称计算。
- 去掉 LX 音源页、歌词页调整、播放信息里的说明文字。

### 改进

- 预览里的行距跟随字号变化，焦点行位置与沉浸页一样在 40% 高度。

## 0.3.46 - 2026-12-05

### Added

- Settings gains "Lyrics page" with live preview: font size, font weight and horizontal inset apply to both the full-screen lyrics and the small window under the artwork.
- The LX source page now shows the priority number, a "first" badge and the last playback result; scripts can be reordered only through the sort button (drag handles), never by long-press.

### Fixed

- Lyrics no longer start word-by-word highlighting before the audio is audible: the clock now checks that the playhead is actually advancing and freezes after half a second of no progress.
- A line keeps the focus until its last word has finished; a word whose end time exceeds the line end no longer gets cut off by the next line.
- The immersive play/pause glyph no longer leaves a ghost: the two symbols are stacked and only their opacity swaps, and the transport buttons dim on press instead of scaling.
- The lyrics surface fades out at the top and bottom edges instead of hard-clipping rows.
- Changing songs resets the renderer completely, so the previous track's baked highlight no longer bleeds into the new one.
- When an LX script hands out a URL the player cannot open, that script is excluded and the next one is tried; if every script fails, official playback takes over with a toast.
- LX scripts get the runtime they expect (setTimeout/setInterval, Buffer, fetch, rsaEncrypt, mobile env), so scripts that used to time out on init now report their sources.
- File-size probing times out after 2.2 s and sends a browser UA, so the info sheet stops sitting on "detecting…".

---

### 新增

- 设置新增「歌词页调整」，带实时预览：字号、字重、左右留白，全屏歌词和封面下的小歌词窗同步生效。
- LX 音源页显示优先级序号、「优先」标记和最近一次播放结果；排序只能通过右上角「排序」按钮拖动把手，长按不再弹菜单。

### 修复

- 歌还没出声时歌词不再自己逐字：时钟会检查播放位置有没有真的前进，半秒没动静就冻结。
- 一句歌词会保持焦点直到最后一个字扫完；词尾时间晚于行尾时也不会被下一句提前打断。
- 沉浸页的播放/暂停图标不再有鬼影：两个符号叠放只切换透明度，控制按钮按下只变暗不缩放。
- 歌词区域上下边缘改为渐变淡出，不再硬生生裁切。
- 切歌时彻底重置渲染器，上一首烘焙好的高亮不会渗到新歌上。
- LX 脚本给的地址播不出来时会排除该脚本并换下一个；全部失败则回退官方音源并提示。
- LX 脚本补齐运行时（setTimeout/setInterval、Buffer、fetch、rsaEncrypt、mobile 环境），之前一导入就「初始化超时」的脚本现在能正常上报音源。
- 文件大小探测超时收到 2.2 秒并带浏览器 UA，播放信息里不会再一直显示「探测中…」。

## 0.3.45 - 2026-12-05

### Fixed

- **iOS**: the immersive lyrics no longer run ahead of the music. The renderer was fed "the user pressed play" instead of the player's actual `timeControlStatus`, so on a stalled stream the words kept wiping while nothing was audible — which also made the next line look pre-highlighted. The clock now freezes while buffering, and a 10-second watchdog pauses playback and says why when no audio arrives.
- **iOS / macOS**: file-size probing fires HEAD and a byte-range request in parallel with a 4-second timeout, so 播放信息 no longer sits on 探测中 for up to sixteen seconds; a CDN that answers neither now shows 未知.
- **iOS / macOS**: automatic source switching and quality downgrades are announced with a toast the moment they happen, instead of only being visible inside 播放信息.
- **iOS**: LX source ordering no longer fights the long-press menu — reordering is the 排序 button plus the drag handle, and the context menu dropped 上移 / 下移.
- **iOS**: a script that throws while loading now reports the real exception immediately instead of waiting ten seconds and claiming 初始化超时.

### Improved

- **iOS**: swiping the lyrics sideways reaches the comments page again — MelismaKit's vertical pan recogniser no longer swallows horizontal drags, and cloud-disk tracks can open comments too.
- **iOS**: the immersive cover is larger (up to 340 pt / 42% of the screen height), and the three-line lyric preview under it now uses the same per-word karaoke renderer as the full lyric page.

---

### 修复

- **iOS**：沉浸页歌词不再跑到音乐前面。之前喂给渲染器的是「用户按了播放」，而不是播放器真实的 `timeControlStatus`——音频流卡住时字还在扫、歌却没响，下一行也因此看起来提前高亮。现在缓冲时时钟直接冻结，另有 10 秒看门狗：一直没声音就暂停并说明原因。
- **iOS / macOS**：文件大小探测改为 HEAD 与 Range 请求并行、4 秒超时，播放信息不会再卡在「探测中…」十几秒；两个请求都不回的 CDN 直接显示「未知」。
- **iOS / macOS**：自动换源和音质降档发生时立刻用 toast 提示，不用点进播放信息才发现。
- **iOS**：LX 音源排序不再和长按菜单打架——排序统一走右上角「排序」加拖动把手，长按菜单去掉了「上移 / 下移」。
- **iOS**：脚本加载时抛错会立刻报出真实异常，而不是干等十秒说「初始化超时」。

### 改进

- **iOS**：歌词页可以左右滑动进评论区了——MelismaKit 的纵向拖动手势不再吞掉水平滑动，云盘歌曲也能打开评论。
- **iOS**：沉浸页封面放大到最多 340pt / 屏高 42%，封面下方那三行歌词改用与全屏歌词相同的逐字渲染。

## 0.3.44 - 2026-12-05

### Added

- **iOS / macOS**: a Playback Info sheet (More → 播放信息) showing the route actually used, served quality, file size, bitrate, format, CDN host and every resolution attempt, with banners for automatic source switching, quality downgrade and trial clips; it also opens with no LX source imported, where it explains that playback is on the official source.
- **iOS**: the tab bar can be customised in Settings → 外观 → 底部栏; any tab except 我的 can be hidden, hiding the tab you are on falls back to the first visible one.
- **iOS / macOS**: the LX source page now shows each script's priority number and a 优先 badge, supports long-press drag reordering, and summarises the last playback at the top.

### Fixed

- **iOS / macOS**: LX playback now follows the user's order literally — the implicit "last successful script first" reorder is gone, so the script labelled #1 is always the first one requested.

---

### 新增

- **iOS / macOS**：新增「播放信息」页（播放页 更多 → 播放信息），显示实际走的音源、实际音质、文件大小、码率、格式、CDN 主机和每一次解析尝试；自动换源、自动降质、试听片段都有单独提示。没有导入 LX 音源时也能打开，会说明当前走的是官方音源。
- **iOS**：设置 → 外观 → 底部栏，可隐藏不需要的标签；「我的」固定不可隐藏，隐藏当前所在标签会自动切到第一个可见标签。
- **iOS / macOS**：LX 音源页重做——每个脚本显示优先级序号和「优先」标记，支持长按拖动排序，顶部卡片直接显示最近一次播放的实际音源、音质与文件大小。

### 修复

- **iOS / macOS**：LX 换源严格按用户排序执行，去掉了「上次成功的脚本优先」的隐式重排——界面上标着第 1 顺位的脚本，就是真正第一个被请求的。

---

## 0.3.43 - 2026-12-05

### Fixed

- **iOS**: the LX source importer now opens a real document picker instead of the SwiftUI file importer, which never appeared inside the settings sheet; any file can be selected, so `.js` scripts are no longer greyed out.
- **iOS / macOS**: cloud-disk tracks refused with -460 ("检测到您的网络环境存在风险") now retry through the plain web endpoint, which uses a different device identity and gets past the risk control far more often.
- **iOS**: the immersive lyrics display link follows the screen's refresh rate now; the old 60 fps cap made ProMotion phones look choppy.
- **iOS**: ghosting on inactive lyric rows while the song moves to the next line — the blur radius now jumps to its target instead of easing over 0.2 s, so rows no longer re-bake repeatedly while the previous bitmap fades out.

---

### 修复

- **iOS**：LX 音源导入改用系统文档选择器。之前用的 SwiftUI 文件选择器在设置 sheet 里根本弹不出来；现在任何文件都能选，`.js` 脚本不会再变成灰色不可点。
- **iOS / macOS**：云盘歌曲碰到 -460「检测到您的网络环境存在风险」时，改走网页端明文接口重试。网页接口用的是另一套设备标识，过风控的概率高得多。
- **iOS**：沉浸页歌词改为跟随屏幕刷新率，不再锁 60 帧；ProMotion 机型不会再显得卡顿。
- **iOS**：换句时非当前行偶发鬼影——模糊半径不再做 0.2 秒渐变，直接跳到目标值，避免多行连续重烘与旧位图淡出叠在一起。

---

## 0.3.42 - 2026-12-05

### Fixed

- **iOS / macOS**: LX scripts now compile and load — corrected the JavaScriptCore source-URL call, the engine loader name clash, and the iOS-missing `UTType` constant.
- **macOS**: release builds no longer require a Developer ID certificate; without one the workflow still produces an ad-hoc signed universal app.

---

### 修复

- **iOS / macOS**：修好 LX 脚本的编译与加载——修正 JavaScriptCore 源码 URL 调用、引擎加载函数重名，以及 iOS 上不存在的 `UTType` 常量。
- **macOS**：发布流程不再依赖 Developer ID 证书；没配证书时照样产出 ad-hoc 签名的 universal app。

---

## 0.3.41 - 2026-12-05

### Added

- **iOS / macOS**: LX source support — import LX `.js` source scripts under Settings → LX 音源, and playback tries them in your order with per-script bitrate fallback.

### Changed

- **iOS / macOS**: only cloud-disk tracks use the official playback URL; everything else is resolved through LX sources. The gray-track unlock switch and its built-in sources are removed.

---

### 新增

- **iOS / macOS**：支持 LX 音源——在「设置 → LX 音源」导入 LX `.js` 脚本，播放时按你的顺序依次尝试，单个脚本内再按音质逐档降级。

### 变更

- **iOS / macOS**：只有云盘歌曲走官方播放地址，其余全部由 LX 音源解析；灰色歌曲解锁开关和内置音源一并移除。

---

## 0.3.40 - 2026-12-05

### Fixed

- **iOS**: the immersive lyrics now sample the player's live position instead of the 0.2-second coarse clock, so word highlighting no longer drifts behind the vocal.
- **iOS**: pausing the track now pushes the transport state to the lyric renderer, so the word sweep stops with the audio instead of continuing on its own.
- **iOS**: switching documents clears the previous one first and shortens the blur transition, removing the ghosting seen when several rows shift at once.

---

### 修复

- **iOS**：沉浸页歌词改用播放器的实时位置取时间，不再用 0.2 秒的粗采样，逐字高亮不会越唱越落后于人声。
- **iOS**：暂停时把播放状态同步给歌词渲染器，逐字扫光随音频一起停住，不会自己继续往前跑。
- **iOS**：换文档前先清掉旧的一份，并缩短模糊过渡时长，去掉多行同时位移时的重影。

---

## 0.3.39 - 2026-12-04

### Changed

- **iOS**: the immersive now-playing lyrics are now drawn by MelismaKit, adding word-by-word sweep, spring scrolling, blur on inactive lines, duet and translation support; the iOS deployment target rises to iOS 18.

---

### 变更

- **iOS**：沉浸播放页歌词改由 MelismaKit 原生渲染，新增逐字扫光、弹簧滚动、非当前行模糊、对唱与翻译支持；iOS 最低版本提高到 18。

## 0.3.38 - 2026-11-22

### Added

- **macOS**: an Add to Playlist button next to the heart in the player bar saves the playing song to one of your playlists in one click (#232, thanks @WillowBranch127).
- **iOS**: a Swipe Left from Lyrics for Comments switch in Settings turns the swipe off for anyone who triggers it by accident; View Comments stays in the now-playing menu (#225).

### Fixed

- **iOS**: skipping to another song now stops the previous one straight away, instead of letting it play on for a few seconds under the new song's title and lyrics (#221).
- **Now playing**: after a relaunch, the restored song's lyrics load right away instead of spinning until you press play (#219).
- **macOS 26**: with Liquid Glass, the page no longer covers part of the floating sidebar; a gap now runs between them, also with the window inactive (#229).
- **macOS**: opening Roam with a song loaded no longer pushes the sidebar up under the window buttons (#227).
- **macOS**: dragging the desktop lyrics no longer brings a minimized or hidden main window back to the front (#187).
- **Comments**: shared comment pictures no longer have a thin white line along the bottom.

---

### 新增

- **macOS**：播放条爱心旁新增「收藏到歌单」按钮，一键把正在播放的歌收藏到歌单（#232，感谢 @WillowBranch127）。
- **iOS**：设置中新增「左滑歌词查看评论」开关，容易误触的话可以关掉；关掉后播放页菜单中的「查看评论」仍然可用（#225）。

### 修复

- **iOS**：切歌时会立刻停掉上一首，不会再在新歌的歌名和歌词下继续播放上一首几秒（#221）。
- **播放页**：重新打开应用后，恢复的歌曲会直接加载歌词，不用等按下播放才出来（#219）。
- **macOS 26**：开启液态玻璃时，主界面不会再盖住悬浮侧边栏的一部分，两者之间留出间距，窗口失去焦点时也一样（#229）。
- **macOS**：有歌曲时打开「漫游」，侧边栏不会再被顶到窗口按钮下面（#227）。
- **macOS**：拖动桌面歌词时，不会再把已最小化或隐藏的主窗口带回前台（#187）。
- **评论**：分享的评论图片底部不会再有一条细白线。

## 0.3.37 - 2026-11-14

![分享评论 · Share a comment](https://raw.githubusercontent.com/missuo/kumone/v0.3.37/docs/releases/0.3.37-comment-share.png)

![macOS 播放页评论 · Comments on the macOS now-playing page](https://raw.githubusercontent.com/missuo/kumone/v0.3.37/docs/releases/0.3.37-macos-comments.png)

### Added

- **Comments**: long-press a comment (right-click on macOS) to share it as a picture — the comment and who wrote it, with the song's title, artist and cover, over the cover's colours — then share it or save it to Photos (copy it on macOS). Copy Comment copies its text.
- **Comments**: on macOS (and iPad), a Lyrics | Comments switch above the now-playing lyrics shows the playing song's comments in their place; songs without lyrics but with comments now get the column too.

### Fixed

- **iOS 17**: tapping the mini player no longer freezes the app with the now-playing page never appearing; the cause has been found and fixed. Swiping from the lyrics to the comments is back on iOS 16/17 (#213).
- **Now playing**: on iPhone, the volume panel now closes when you tap anywhere else on the page, not only the speaker button again.

---

### 新增

- **评论**：长按一条评论（macOS 上右键）即可把它分享成一张图片：评论内容和评论者，配上歌名、歌手和专辑封面，底色取自封面；可以直接分享或保存到相册（macOS 上为拷贝图片）。「复制评论」可复制评论文字。
- **评论**：macOS（以及 iPad）播放页的歌词上方新增「歌词 | 评论」切换，可在歌词的位置查看正在播放歌曲的评论；没有歌词但有评论的歌曲也会显示这一栏。

### 修复

- **iOS 17**：点击迷你播放条后应用卡死、播放页一直出不来的问题已找到原因并修复；iOS 16/17 上也恢复了歌词左滑查看评论（#213）。
- **播放页**：iPhone 上打开音量面板后，点页面其他任意位置即可关闭，不必再点一次喇叭按钮。

## 0.3.36 - 2026-11-14

### Fixed

- **Third-party sources**: for songs Kuwo won't serve, its 11-second clip suggesting Kuwo Music is no longer played as the song; the next source is tried instead, and copies of the clip already in the cache are removed (#212).
- **iOS 16/17**: opening the now-playing page from the mini player no longer freezes the app on iOS 17. These systems show the lyrics alone; the song's comments stay in its More menu (#213).
- **Comments**: the comments beside the iPhone lyrics no longer keep spinning after a load is interrupted; they load again on their own (#214).
- **iOS**: "Unable to play" now says why — the request that failed, or the code the service answered with when it gave no playback address (#209).

---

### 修复

- **第三方音源**：酷我不给播放的歌，它返回的「建议去酷我音乐收听」的 11 秒提示音不再被当成歌曲播放，会改为尝试下一个音源，已经缓存的这段提示音也会被清掉（#212）。
- **iOS 16/17**：在 iOS 17 上从迷你播放条打开播放页不会再卡死。这两个系统上播放页只显示歌词，评论仍可在歌曲的「更多」菜单中查看（#213）。
- **评论**：iPhone 歌词旁的评论在加载被打断后不会再一直转圈，会自动重新加载（#214）。
- **iOS**：「无法播放」提示现在会写明原因：请求失败的原因，或网易云没给播放地址时返回的代码（#209）。

## 0.3.35 - 2026-11-13

### Added

- **Comments**: on the iPhone now-playing page, swipe left from the lyrics to the song's comments, and right to return; two dots show which page is up. Comments load when you first turn to them and follow the song that is playing.

### Fixed

- **Playback**: a request for a song's playback address that drops, times out or meets a server error is retried once, instead of failing at once with "Unable to play" or switching to a third-party source (#210).
- **iOS**: songs the service can play no longer keep playing from a third-party source copy in the cache; that copy is only used when the service refuses the song. Thanks @yuanruoyu515 (#205, closes #206).
- **iOS 16/17**: the now-playing page no longer stops part way when it opens from the mini player, leaving it short of the top; it now opens as a full-screen page (#213).

---

### 新增

- **评论**：iPhone 播放页的歌词向左滑即可查看这首歌的评论，向右滑回到歌词，底部两个小圆点提示当前页。评论在第一次翻到时才加载，并跟随正在播放的歌曲切换。

### 修复

- **播放**：获取播放地址的请求断线、超时或遇到服务器错误时会自动重试一次，不再直接提示「无法播放」或转到第三方音源（#210）。
- **iOS**：网易云能播放的歌曲，不再一直播放缓存里的第三方音源副本；只有网易云拒绝时才会使用它。感谢 @yuanruoyu515（#205，关闭 #206）。
- **iOS 16/17**：从迷你播放条打开播放页时，不会再停在半路、没有铺满屏幕，现在以全屏页面打开（#213）。

## 0.3.34 - 2026-11-12

### Added

- **Comments**: read a song's comments from its context menu, or on iOS from the now-playing page's More menu — top comments first, then the latest, loading more as you scroll, with the reply each one answers and its likes. Signed in, you can like a comment or take the like back (#113).
- **Search**: on iOS every playlist can be searched (the magnifying glass, or pull down), not only Liked Songs; tapping a result plays the whole playlist from that song (#185).
- **Cloud Disk**: search by song, artist, album or uploaded file name, on macOS and iOS. The cloud disk now loads every song instead of the first 1,000, so search and Play All cover them all (#186).

### Improved

- **iOS**: Daily Recs drops the large cover banner at the top, so the songs start right below the date, title and Play All.

---

### 新增

- **评论**：从歌曲的右键 / 长按菜单，或 iOS 播放页的「更多」菜单查看歌曲评论——先显示热门评论，再显示最新评论，滚动时自动加载更多，并显示所回复的评论和点赞数。登录后可以给评论点赞或取消点赞（#113）。
- **搜索**：iOS 上所有歌单都可以在歌单内搜索（右上角放大镜，或在列表顶部下拉），不再只限「我喜欢的音乐」；点搜索结果会从这首开始播放整个歌单（#185）。
- **音乐云盘**：macOS 和 iOS 都可以按歌名、歌手、专辑或上传的文件名搜索。云盘现在会加载全部歌曲，不再只加载前 1000 首，搜索和「播放全部」都覆盖所有歌曲（#186）。

### 改进

- **iOS**：每日推荐去掉了顶部的大封面横幅，日期、标题和「播放全部」下面直接就是歌曲列表。

## 0.3.33 - 2026-11-12

### Added

- **Login**: sign in with a Cookie when QR or SMS login does not work — paste a browser Cookie with `MUSIC_U` (and optionally `__csrf`); it is verified on its own before it replaces the current session. Thanks @mvanhorn (#176, closes #150).
- **Recommendations**: add a song or an artist to the account's music blacklist from a song's menu, the now-playing page's More menu or an artist page, on macOS and iOS. The daily recommendations' "Not interested" is now on iOS too. Thanks @yamakze (#195).

### Fixed

- **Recently Played**: lists the songs you played last, newest first, with when each was played, as the official app does; it used to show the listening ranking by play count, which stays available under Top This Week and Top All Time (#198).
- **Storage**: the device's used space counts purgeable space as available, matching the system's storage settings (#199).

### Improved

- **macOS**: on Sequoia the sidebar's first item sits where the system sidebar put it, and Back returns to the front of the page title, following the page's edge, with hover and press feedback. Thanks @yamakze (#196).
- **macOS**: built with the macOS 27.2 SDK, so on macOS 27 the window takes on the system's current look, such as the new traffic-light buttons (#197).

---

### 新增

- **登录**：扫码或短信登录用不了时，可以用 Cookie 登录——粘贴浏览器里包含 `MUSIC_U`（可选 `__csrf`）的 Cookie，验证通过后才会替换当前会话。感谢 @mvanhorn（#176，关闭 #150）。
- **推荐**：在 macOS 和 iOS 上，可以从歌曲菜单、播放页「更多」菜单或歌手页，把单曲或音乐人加入账号的音乐黑名单。每日推荐的「不感兴趣」也来到了 iOS。感谢 @yamakze（#195）。

### 修复

- **最近播放**：按播放时间从新到旧列出最近听过的歌，并显示播放时间，与官方 App 一致；此前显示的是按播放次数排序的听歌排行，现在保留在「本周排行」和「总排行」中（#198）。
- **存储空间**：设备已用空间把可清除空间算作可用，与系统的存储设置一致（#199）。

### 改进

- **macOS**：Sequoia 上侧栏首项的位置与系统侧栏一致；返回按钮回到页面标题前，跟随页面边缘，并有悬浮和按下反馈。感谢 @yamakze（#196）。
- **macOS**：改用 macOS 27.2 SDK 构建，在 macOS 27 上窗口会使用系统当前的外观，例如新的红绿灯按钮（#197）。

## 0.3.32 - 2026-11-09

### Added

- **iOS**: eight sound-effect presets and a ten-band custom equalizer on the now-playing page and in Settings, with a live response curve. A change applies to the playing track without rebuilding the player (#191).

### Improved

- **iOS**: the app follows the system language, English or Simplified Chinese, as the macOS app does (#191).
- **Localization**: the English interface is complete on macOS, iOS and CarPlay. Album, playlist, artist and search pages, the iOS updater and CarPlay no longer fall back to Chinese, and VoiceOver reads the now-playing buttons in English. CarPlay play counts use K/M/B in English.
- **Downloads**: a failed download now says why — the service's own reason (such as a risk-control refusal) or the system error code — instead of only asking you to check the network (#141).

---

### 新增

- **iOS**：播放页和设置里新增八种音效预设和十段自定义均衡器，并带实时频率响应曲线。切换后直接作用于当前播放，不用重建播放器（#191）。

### 改进

- **iOS**：与 macOS 一样跟随系统语言，支持英文和简体中文（#191）。
- **本地化**：macOS、iOS 与 CarPlay 的英文界面补齐。专辑、歌单、歌手与搜索页面、iOS 更新流程和 CarPlay 不再夹杂中文，播放页按钮的 VoiceOver 朗读也有了英文。CarPlay 的播放次数在英文下使用 K/M/B。
- **下载**：下载失败时会说明原因（如服务端的风控拒绝）或系统错误码，而不再只提示检查网络（#141）。

## 0.3.31 - 2026-11-09

### Fixed

- **Downloads**: lossless and Hi-Res downloads no longer fail with "Audio verification failed": the CDN labels FLAC files as MP3, and that label no longer rejects a file whose checksum and decoding are already verified (#147).

---

### 修复

- **下载**：无损和 Hi-Res 音质下载不再报「音频校验失败」。CDN 会把 FLAC 文件标成 MP3 类型，现在不再因为这个标签拒收已通过校验和解码验证的文件（#147）。

## 0.3.30 - 2026-11-09

### Fixed

- **macOS**: on macOS 15 Sequoia, the toolbar search field stays at the trailing end of the window instead of sitting beside the sidebar toggle and covering the page title (#188).
- **macOS**: on macOS 15 Sequoia, the sidebar is back to the system sidebar material, flush with the window edge, and the toolbar is back to its standard height (#193).

---

### 修复

- **macOS**：在 macOS 15 Sequoia 上，工具栏搜索框保持在窗口右侧，而不再挤在侧栏按钮旁边挡住页面标题（#188）。
- **macOS**：在 macOS 15 Sequoia 上，侧栏恢复系统原生侧栏材质并贴齐窗口边缘，工具栏恢复标准高度（#193）。

## 0.3.29 - 2026-11-06

### Fixed

- **macOS**: the now-playing page opens and closes cleanly — the page title, search field and sidebar toggle no longer hang over it while it moves, it no longer snaps into place at the end, and the thin white line beside the window buttons is gone; its collapse button is larger, sits in the top-right corner and always answers clicks.
- **iOS**: adding a song to a playlist from the now-playing page shows the confirmation over the page; a song that is already in the playlist says so, and any other failure is shown inside the playlist picker (#182).
- **iOS**: the search field stays visible when the Search tab opens.

### Improved

- **macOS**: hiding and showing the sidebar is smooth — the sidebar stays put and the page slides over it, the toggle never leaves its place beside the window buttons, the page title moves with the page, and View → Hide/Show Sidebar (⌃⌘S) is back.
- **macOS**: the back button follows the sidebar toggle and, like it, is drawn without a glass capsule.
- **macOS**: in the player bar, the like button sits right after the song title.

---

### 修复

- **macOS**：播放页的打开和收起更干净——移动过程中页面标题、搜索框和侧栏按钮不再浮在播放页上，结束时不再突然跳一下，红绿灯旁的白色细线也没有了；收起按钮更大，移到右上角，并且每次点击都能响应。
- **iOS**：在播放页把歌曲收藏到歌单时，提示直接显示在播放页上；歌单里已有这首歌时会明确提示，其他失败会显示在歌单选择框里（#182）。
- **iOS**：打开搜索页时搜索框保持可见。

### 改进

- **macOS**：收起和展开侧栏不再卡顿——侧栏固定不动，由右侧页面滑动覆盖；切换按钮始终在红绿灯旁边不动，页面标题跟随页面移动，「显示」菜单中的「隐藏/显示边栏」（⌃⌘S）也恢复了。
- **macOS**：返回按钮跟在侧栏按钮之后，并和它一样去掉了玻璃胶囊。
- **macOS**：播放条里的「喜欢」按钮紧跟在歌名后面。

## 0.3.28 - 2026-11-04

### Improved

- **macOS**: the bundle identifier is now `sb.moe.kumone`. After updating, settings and caches start fresh, the first-launch check appears once more, the iCloud sync passphrase has to be entered again and system permissions (such as notifications) need granting again; sign-in and offline downloads carry over.
- **iOS**: the bundle identifier is now `sb.moe.kumone-ios`. AltStore and other sideloading tools install it as a separate app; once it is set up, the old one can be deleted.

---

### 改进

- **macOS**：bundle ID 改为 `sb.moe.kumone`。更新后设置和缓存会重置，需要再做一次首次启动验证、重新输入 iCloud 同步口令，并重新授予通知等系统权限；登录状态和离线下载保留。
- **iOS**：bundle ID 改为 `sb.moe.kumone-ios`。AltStore 等侧载工具会把它装成一个新的 App，设置好之后可以删除旧版。

## 0.3.27 - 2026-11-04

### Added

- **iOS + macOS**: a short first-launch check — answer two simple arithmetic questions to get started.

### Improved

- **iOS + macOS**: sign-in, recommendation and library screens no longer name a specific service — the QR sign-in now just says to scan with the official app.
- **iOS**: the bundle identifier is `sb.moe.kumone` again.

---

### 新增

- **iOS + macOS**：首次启动新增一个小验证——答对两道简单的算术题即可开始使用。

### 改进

- **iOS + macOS**：登录、推荐和资料库页面不再出现具体服务的名称，扫码登录改为提示用官方 App 扫码。
- **iOS**：bundle ID 恢复为 `sb.moe.kumone`。

## 0.3.26 - 2026-11-03

### Added

- **macOS**: desktop lyrics now sing along — with 逐字歌词（卡拉OK） on, the floating line lights up character by character from the song's word timings, the same wipe as the now-playing page; it freezes while paused and keeps running with the main window hidden (#174).

### Improved

- **macOS**: the About window credits MOE AI LLC.

---

### 新增

- **macOS**：桌面歌词支持逐字卡拉 OK——开启「逐字歌词（卡拉OK）」后，悬浮歌词按歌曲的逐字时间逐个亮起，与播放页同一套扫光；暂停时停住，主窗口隐藏时照常运行（#174）。

### 改进

- **macOS**：关于窗口的版权署名改为 MOE AI LLC。

## 0.3.25 - 2026-11-03

### Added

- **iOS + macOS**: a new app icon — a geometric K monogram in white on the app's vermilion accent, drawn as an Icon Composer bundle so macOS 26 renders it with the system's glass treatment (#173).
- **macOS**: a native menu bar player — cover, title, artist, elapsed time and a like button, with play/pause, previous, next and Settings in its overflow menu. Off by default; turn it on under Settings → 通用 → 在菜单栏显示. Thanks @yamakze (#155, closes #132).
- **iOS**: a landscape "immersive lyrics" (karaoke) player style — centred word-by-word lyrics on a slowly drifting blurred-cover backdrop, with the track info bottom-left and the transport bottom-right; pick it under Settings → 外观 → 横屏播放页样式 (defaults to the classic two-column layout). Thanks @yxxbc (#167).
- **iOS**: iPhone Duo support — track rows and the album/artist pages follow the inner display's regular size classes, and shelves stop at the trailing status-bar column instead of drawing into it (#170).
- **iOS**: a TestFlight build configuration (`make testflight`); TestFlight and App Store builds skip the launch-time update check and the TrollStore / IPA update controls in Settings (#172).

### Fixed

- **iOS + macOS**: editing a search query and searching the previous text again no longer shows an empty "没有找到相关结果" — responses for an older query are dropped, loading is tracked per tab, and a failed request is retried on the next submit instead of being cached as empty (#162, fixes #159).
- **macOS**: the search field inside a playlist (e.g. 我喜欢的音乐) no longer loses focus after every typed or deleted character — filtering now refreshes the song rows instead of reloading the whole table. Based on the analysis by @menglongyanyu (#156, fixes #142).
- **iOS**: tapping the Dynamic Island / system Now Playing brings the app to the foreground more reliably — playback now runs under an `MPNowPlayingSession` bound to the player, re-claimed on resume; installs that cannot activate a session fall back to the shared Now Playing centers so lock-screen and Control Center controls still appear. Thanks @yxxbc (#167, #171; #40, #124).
- **iOS**: the bottom transport buttons no longer shift sideways for a moment when the track changes, and old and new lyrics no longer cross-fade on top of each other (#167, #171).
- **macOS**: the CoreAudio overload callback is now delivered asynchronously, removing a rare deadlock while the audio engine is torn down or restarted. Thanks @yamakze (#153).

### Improved

- **macOS**: the app is about 57% smaller (bundle 205 → 88 MB) — the ~107 MB Metal kernels for stem separation ship compressed and are unpacked on first use, and release builds strip local symbols with the dSYM kept for crash symbolication. Thanks @yamakze (#153).
- **macOS**: progressive playback no longer keeps the not-yet-decoded part of a download in memory — it is read back from the on-disk cache mirror in 32 KiB chunks, so peak memory stays flat regardless of file size. Thanks @yamakze (#164, #161).
- **macOS**: switching tracks quickly cancels the previous track's source resolution, lyrics, prefetch download and analysis instead of letting them finish in the background; a shared download is only cancelled once its last consumer leaves. Thanks @yamakze (#165, #161).
- **macOS**: with AutoMix off, the next track is no longer prefetched and analysed during plain playback; turning AutoMix on resumes the preparation. Thanks @yamakze (#166, #161).
- **iOS**: tighter browsing pages — less space between sections and between a section title and its cards, single-line shelf titles, and no blank band under each shelf (#170).

---

### 新增

- **iOS + macOS**：全新 App 图标——朱红底色上的白色几何 K 字母，以 Icon Composer 包提供，macOS 26 会用系统玻璃效果渲染（#173）。
- **macOS**：原生菜单栏播放器——封面、歌名、歌手、播放时间和喜欢按钮，播放/暂停、上一首、下一首与设置入口收纳在更多菜单中。默认关闭，在 设置 → 通用 → 在菜单栏显示 开启。感谢 @yamakze（#155，关闭 #132）。
- **iOS**：横屏「沉浸歌词（卡拉 OK）」播放页样式——逐字扫光的歌词居中显示，背景是缓慢漂移的模糊封面，左下角曲目信息、右下角播放控制；在 设置 → 外观 → 横屏播放页样式 中选择（默认仍为经典双栏）。感谢 @yxxbc（#167）。
- **iOS**：适配 iPhone Duo——歌曲行和专辑、歌手页面按内屏的 regular 尺寸类布局，推荐栏在右侧状态栏列处截止，不再画进去（#170）。
- **iOS**：新增 TestFlight 构建配置（`make testflight`）；TestFlight 与 App Store 版本不再在启动时检查更新，设置里也不再显示 TrollStore / IPA 更新入口（#172）。

### 修复

- **iOS + macOS**：修改搜索词后再搜回之前的文本不再显示空的「没有找到相关结果」——旧搜索词的响应会被丢弃，加载状态按标签页分别记录，失败的请求下次提交时会重试而不是被当作空结果缓存（#162，修复 #159）。
- **macOS**：歌单内（如 我喜欢的音乐）的搜索框不再每输入或删除一个字符就失去焦点——过滤时只刷新歌曲行而不再整表重载。基于 @menglongyanyu 的分析（#156，修复 #142）。
- **iOS**：点击灵动岛 / 系统正在播放更可靠地把 App 拉回前台——播放现在挂在绑定到播放器的 `MPNowPlayingSession` 下，恢复播放时会重新声明；无法激活会话的安装会回退到共享的正在播放中心，锁屏和控制中心的控制按钮仍会出现。感谢 @yxxbc（#167、#171；#40、#124）。
- **iOS**：换歌瞬间底部控制按钮不再横向跳动，新旧歌词也不再交叉淡入淡出叠在一起（#167、#171）。
- **macOS**：CoreAudio 过载回调改为异步投递，消除音频引擎销毁或重启时偶发的死锁。感谢 @yamakze（#153）。

### 改进

- **macOS**：App 体积缩小约 57%（包体 205 → 88 MB）——人声分离用的约 107 MB Metal 内核改为压缩内置、首次使用时解压，Release 构建剥离本地符号并单独保留 dSYM 以便崩溃符号化。感谢 @yamakze（#153）。
- **macOS**：边下边播不再把尚未解码的下载内容留在内存里——改为从磁盘缓存镜像按 32 KiB 分块读回，峰值内存不再随文件大小增长。感谢 @yamakze（#164、#161）。
- **macOS**：快速切歌会取消上一首的音源解析、歌词、预取下载和分析，不再让它们在后台跑完；共享的下载只在最后一个使用者退出时才取消。感谢 @yamakze（#165、#161）。
- **macOS**：关闭 AutoMix 时，普通播放不再预取和分析下一首；开启后恢复准备流程。感谢 @yamakze（#166、#161）。
- **iOS**：浏览页面更紧凑——板块之间、板块标题与卡片之间的间距缩小，推荐栏标题单行显示，每个推荐栏下方不再留空白带（#170）。

## 0.3.24 - 2026-10-28

### Fixed

- **iOS**: the mini player briefly lost its layout after leaving the Now Playing screen — the accessory placement reads nil for a few seconds while the zoom transition returns it to the tab bar, and the last reported placement is now kept through that interval.

### Improved

- **iOS + macOS**: every request is now routed through the eapi as the desktop client; phone-number login and following an artist answer -460 (检测到您的网络环境存在风险) through the eapi, so those calls and the SMS code go through the plain web API, and the QR login uses type 3 with the /nuser/account/get account lookup, as the desktop client does.

---

### 修复

- **iOS**：从正在播放页面返回后，迷你播放器会短暂丢失布局——缩放过渡回到标签栏的几秒内 accessory 位置读取为 nil，现在这段时间内保留上一次上报的位置。

### 改进

- **iOS + macOS**：所有请求改走 eapi 并以桌面客户端身份发送；手机号登录和关注歌手在 eapi 下返回 -460（检测到您的网络环境存在风险），这几个调用和短信验证码改走普通 Web API，扫码登录改用 type 3 并通过 /nuser/account/get 查询账号，与桌面客户端一致。

## 0.3.23 - 2026-10-27

### Fixed

- **iOS + macOS**: liking a song no longer fails with "当前环境异常，已取消喜欢" — the like, removing a song from Personal FM and song details now go through the desktop-client API as a device that stays the same across launches it (#81).

### Improved

- **iOS + macOS**: every desktop-client request — playback URLs, downloads, search, charts — now identifies this install with a device ID made once and kept, instead of a constant every install shared, which the risk control had started to refuse.

---

### 修复

- **iOS + macOS**：点击喜欢不再提示「当前环境异常，已取消喜欢」——喜欢、私人漫游中移除歌曲和歌曲详情改走桌面客户端接口，并以每次启动都相同的设备 ID 发送请求（#81）。

### 改进

- **iOS + macOS**：所有桌面客户端接口（播放地址、下载、搜索、排行榜）改用安装时生成并持久保存的设备 ID，不再所有用户共用同一个标识——风控已开始拒绝这种请求。

## 0.3.22 - 2026-10-27

### Added

- **iOS + macOS**: a setting to stop the now-playing artwork from opening the album when clicked — Settings → 点击封面打开专辑, on by default. Thanks @danielzmeow (#144, closes #143).
- **iOS + macOS**: word-by-word lyrics now run for every song — when there is no verbatim timing for a track, the line's time is spread across its characters, so the karaoke wipe no longer falls back to plain line highlighting. Punctuation and spaces light up with the character before them instead of taking singing time of their own.

### Fixed

- **macOS**: the collapse chevron on the immersive now-playing page is clickable again — the hidden toolbar's sidebar-toggle slot was swallowing the click, so the page only answered to Escape.
- **iOS + macOS**: translations and romaji line up with verbatim lyrics that start a few hundred milliseconds off the plain lyric grid (those lines used to show no translation), and a song that ships verbatim lyrics without a plain body shows its lyrics instead of none.
- **iOS + macOS**: the English settings page no longer shows untranslated labels for the now-playing mode, ambient colour, desktop lyrics and update options. Thanks @danielzmeow (#145).

---

### 新增

- **iOS + macOS**：新增「点击封面打开专辑」开关（设置 → 播放页），默认开启；关闭后播放页点击封面不再跳转到专辑。感谢 @danielzmeow（#144，关闭 #143）。
- **iOS + macOS**：逐字歌词覆盖所有歌曲——没有逐字时间轴的歌曲，把每行时长按字分摊，卡拉OK 式逐字点亮不再退回整行高亮；标点和空格不再占用演唱时间，跟随前一个字点亮。

### 修复

- **macOS**：沉浸式播放页左上角的收起按钮恢复可点击——此前被隐藏工具栏中侧边栏开关的占位区域挡住，只能按 Esc 关闭。
- **iOS + macOS**：逐字歌词与普通歌词时间轴相差几百毫秒时，翻译和罗马音不再丢失；只有逐字歌词、没有普通歌词的歌曲也能正常显示歌词。
- **iOS + macOS**：英文界面的设置页补齐了播放页模式、环境色、桌面歌词、更新等选项的翻译。感谢 @danielzmeow（#145）。

## 0.3.21 - 2026-10-19

### Added

- **iOS + macOS**: offline downloads — download songs and whole playlists for offline listening, with a 「已下载」 library and a storage page to see usage and manage space. Thanks @xyspg (#111).
- **macOS**: customizable keyboard shortcuts for playback actions, plus optional system-wide (global) hotkeys — set them under Settings → 快捷键. Global hotkeys are off by default. Thanks @WillowBranch127 (#125, closes #122).
- **iOS + macOS**: iCloud sync (off by default) — continue playback where another device left off, keep settings in sync, and optionally share your sign-in between devices through iCloud Drive or a folder you choose. Shared sign-ins are encrypted with a sync password you set, and signing out revokes the session once no other device is using it. Thanks @yamakze (#138).

### Fixed

- **iOS + macOS**: Audio now retries on the twin CDN host when one host is unreachable — fixing playback that occasionally stalled mid-queue (progress kept running) or wouldn't replay a just-played song on a poor network. Thanks @xyspg (#115, closes #106).
- **macOS**: AutoMix no longer jumps the playhead backward (misaligning the progress bar and lyrics) when you pause and then resume. Thanks @WillowBranch127 (#126).
- **macOS**: AutoMix no longer drops out briefly when you resume after a pause. Thanks @XerWandeRer (#140, closes #136).
- **macOS**: scrolling the lyrics with a trackpad or mouse wheel no longer snaps back to the current line, and lines stay unblurred while you scroll. Thanks @xyspg (#139).
- **macOS**: the window buttons stay in place on the immersive now-playing page. Thanks @yxxbc (#130, closes #128).
- **macOS**: the Settings sub-pages (存储空间, 快捷键) have a back button that no longer overlaps the window controls, and Settings reopens on its main page. Thanks @yamakze (#135).

### Improved

- **iOS + macOS**: the now-playing page uses far less CPU — on macOS about 5% of a core while playing instead of about 50% — and frees its memory while the window is minimised. Thanks @yxxbc (#129, closes #131).
- **macOS**: large playlists such as Liked Songs (1,000+ songs) scroll and load much more smoothly, artwork is decoded at the size it is shown, and the sidebar animates with less work. After updating, each cached song is downloaded once more on its next play. Thanks @morefreefg (#127).
- **macOS**: Settings is tidier — AutoMix shows its options only when it is on, keyboard shortcuts switch between in-app and global with a segmented control, and clearing the song cache now runs right away without a confirmation. Thanks @yamakze (#135).
- **macOS**: on macOS 26 and later the app now uses the current system window style. Thanks @yxxbc (#130).

---

### 新增

- **iOS + macOS**：离线下载——可下载单曲和整个歌单离线收听,新增「已下载」库和存储用量 / 管理页。感谢 @xyspg（#111）。
- **macOS**：可自定义播放等操作的键盘快捷键,并支持可选的全局(系统级)快捷键——在 设置 → 快捷键 里设置,全局快捷键默认关闭。感谢 @WillowBranch127（#125，关闭 #122）。
- **iOS + macOS**：iCloud 同步(默认关闭)——在另一台设备上接续播放、同步设置,并可通过 iCloud 云盘或自选文件夹在设备间共享登录。共享的登录信息以你设置的同步密码加密,退出登录时若已没有其他设备在用该会话,会一并注销。感谢 @yamakze（#138）。

### 修复

- **iOS + macOS**：音频在某个 CDN 主机不可达时会自动重试其孪生主机——修复了弱网下偶发的「队列中途卡住(进度还在走)」和「刚听过的歌无法重播」。感谢 @xyspg（#115，关闭 #106）。
- **macOS**：AutoMix 暂停后恢复播放时,播放头不再往回跳(导致进度条和歌词错位)。感谢 @WillowBranch127（#126）。
- **macOS**：AutoMix 暂停后恢复播放时不再短暂断音。感谢 @XerWandeRer（#140，关闭 #136）。
- **macOS**：用触控板或鼠标滚轮翻看歌词时不再被拉回当前句,滚动期间歌词也不再模糊。感谢 @xyspg（#139）。
- **macOS**：沉浸式播放页上的窗口按钮不再错位。感谢 @yxxbc（#130，关闭 #128）。
- **macOS**：设置的二级页面(存储空间、快捷键)返回按钮不再与窗口控件重叠,重新打开设置时回到首页。感谢 @yamakze（#135）。

### 改进

- **iOS + macOS**：播放页的 CPU 占用大幅降低——macOS 上播放时约占 5% 个核心,此前约 50%——窗口最小化时还会释放内存。感谢 @yxxbc（#129，关闭 #131）。
- **macOS**：「我喜欢的音乐」等大歌单(1000 首以上)加载和滚动更流畅,封面按显示尺寸解码,侧边栏动画开销更小。更新后,已缓存的歌曲下次播放时会重新下载一次。感谢 @morefreefg（#127）。
- **macOS**：设置更简洁——AutoMix 仅在开启后显示子选项,快捷键用分段控件切换应用内 / 全局,清除歌曲缓存改为直接执行,不再弹出确认。感谢 @yamakze（#135）。
- **macOS**：在 macOS 26 及以上版本,应用改用当前的系统窗口样式。感谢 @yxxbc（#130）。

## 0.3.20 - 2026-10-03

### Added

- **macOS** (experimental): AutoMix — an Apple-Music-style continuous-playback mode with beat-matched transitions, optional stem separation, loudness compensation and an output-device picker, on a new dual-deck AVAudioEngine backend. Off by default; turn it on in Settings. Thanks @XerWandeRer (#102).
- **iOS**: search and sort within the Liked Songs playlist. Thanks @yamakze (#121).
- **Release**: every release now also ships an AltStore / SideStore source (`altstore.json`) for one-tap sideload updates. Thanks @vancez (#112).

### Fixed

- **iOS + macOS**: home-page loading placeholders and the 新碟上架 album cards stay within the content width instead of overflowing it. Thanks @sld272 (#119).

---

### 新增

- **macOS**（实验性）：AutoMix——类 Apple Music 的连续播放模式,支持节拍对齐的过渡、可选的人声 / 伴奏分离、响度补偿与输出设备选择,基于全新的双 deck AVAudioEngine 后端。默认关闭,可在设置里开启。感谢 @XerWandeRer（#102）。
- **iOS**：「我喜欢的音乐」歌单内支持搜索与排序。感谢 @yamakze（#121）。
- **发布**：每次发布额外提供 AltStore / SideStore 源（`altstore.json`),可在 AltStore 里一键更新侧载。感谢 @vancez（#112）。

### 修复

- **iOS + macOS**：首页加载占位与「新碟上架」专辑卡片不再超出内容宽度。感谢 @sld272（#119）。

## 0.3.19 - 2026-09-23

### Added

- **iOS + macOS**: an optional on-disk song cache (on by default, 100–1000 MB) — recently played tracks play from local storage, so replays work offline and rapid track switching is smoother; adjust the size or clear it in Settings. Thanks @yamakze (#109, part of #106).
- **iOS + macOS**: per-source control for grey (unavailable) tracks — enable or disable each fallback audio source (酷狗 / 酷我 / …) in Settings, plus stricter title/artist/duration match validation so a wrong song is no longer substituted. Thanks @yamakze (#104, addresses #77).

### Fixed

- **macOS**: the Settings 「播放页模式」 picker now offers only the two layouts macOS actually renders (黑胶 / 经典) instead of four. (#105)
- **macOS**: the now-playing page slides in more smoothly — the titlebar and ambient tint fade out as the page rises, the arrow cursor no longer leaks from the sidebar divider onto the page, and the artwork cross-fades in. Thanks @sld272 (#100).
- **iOS**: tapping a track's cover in a list now plays it directly instead of opening the album, and the now-playing volume control moved into a compact popover. Thanks @yamakze (#108, part of #106).

---

### 新增

- **iOS + macOS**：可选的本地歌曲缓存(默认开启,100–1000 MB)——最近听过的歌从本地播放,断网也能重播、快速切歌更顺;可在设置里调整大小或清除。感谢 @yamakze（#109，#106 的一部分）。
- **iOS + macOS**：灰色(无版权)歌曲的音源可逐个开关——在设置里启用 / 禁用每个备用音源(酷狗 / 酷我 / …),并加入更严格的标题 / 歌手 / 时长匹配校验,不再匹配到错误的歌曲。感谢 @yamakze（#104，缓解 #77）。

### 修复

- **macOS**：设置里的「播放页模式」现在只提供 macOS 实际支持的两种(黑胶 / 经典),不再显示四种。（#105）
- **macOS**：进入播放页的动画更顺滑——标题栏与环境色随页面升起淡出,侧栏分隔条的箭头光标不再渗到播放页上,封面淡入。感谢 @sld272（#100）。
- **iOS**：列表里点击歌曲封面现在直接播放,而不是进入专辑,播放页音量改为紧凑的弹出条。感谢 @yamakze（#108，#106 的一部分）。

## 0.3.18 - 2026-09-16

### Added / 新增

- **iOS + macOS**: a sleep timer — stop playback after a set duration or at the end of the current track, from the 播放 menu (macOS) or the now-playing more-actions menu (iOS). Thanks @yamakze (#98, closes #96).
- **iOS + macOS**：新增睡眠定时——可在设定时长后、或当前歌曲播完后停止播放,入口在「播放」菜单(macOS)或播放页的更多菜单(iOS)。感谢 @yamakze（#98，关闭 #96）。
- **iOS + macOS**: jump from a playing track to its artist or album page (and play from there) via the artwork / track menu. Thanks @yamakze (#95, closes #80).
- **iOS + macOS**：可从正在播放的歌曲跳转到其歌手或专辑页并从那里播放(通过封面 / 歌曲菜单)。感谢 @yamakze（#95，关闭 #80）。
- **macOS**: an ambient background behind the main window derived from the current track's artwork — a soft color wash plus a subtle titlebar tint that follows the playing song. On by default; toggle it off or adjust the intensity in Settings. Thanks @yamakze (#86).
- **macOS**：主窗口新增取自当前封面的氛围背景——柔和的色彩铺底 + 淡淡的标题栏染色，随播放歌曲变化。默认开启,可在设置里关闭或调节强度。感谢 @yamakze（#86）。
- **iOS**: the artwork ambient background is now available on iOS too, with the same toggle + intensity slider in Settings. Thanks @yamakze (#99).
- **iOS**：封面氛围背景现在 iOS 也支持,设置里同样有开关与强度滑块。感谢 @yamakze（#99）。

### Fixed / 修复

- **macOS**: the now-playing artwork no longer snaps out of place during the open/close transition when the image finishes loading mid-animation. Thanks @Perfect9s (#92).
- **macOS**：进入 / 退出播放页时,封面即使在动画途中才加载完也不再错位跳动。感谢 @Perfect9s（#92）。
- **macOS**: the main-window titlebar ambient tint now matches the app's light/dark appearance instead of lagging a step behind it. Thanks @yamakze (#93).
- **macOS**：主窗口标题栏的氛围染色现在会正确匹配 App 的浅色 / 深色外观,不再慢一拍。感谢 @yamakze（#93）。
- **macOS**: switching a fixed theme (Light/Dark) back to "follow system" now updates the native titlebars of both the main and Settings windows immediately, via `NSApp.appearance`. (#94)
- **macOS**：把固定主题(浅色 / 深色)切回「跟随系统」时,主窗口与设置窗口的原生标题栏现在会通过 `NSApp.appearance` 立即同步。（#94）

- **macOS**: the toolbar search field and the floating player bar now keep more clearance from the window's rounded corners, so their capsules no longer nearly touch the window edges and the inner/outer corner radii stop visually merging. (#88)
- **macOS**：工具栏搜索框与悬浮播放条现在与窗口圆角保持更多间距,不再几乎贴住窗口边缘,内外圆角也不再互相干扰。（#88）
- **macOS**: the album artwork in the player bar and the immersive now-playing page no longer shows a stray blue focus ring (macOS 27 drew the system focus ring on those decorative artwork buttons). (#97)
- **macOS**：播放条与沉浸播放页的专辑封面不再出现多余的蓝色聚焦边框（macOS 27 会在这些装饰性封面按钮上绘制系统聚焦环）。（#97）

## 0.3.17 - 2026-09-10

### Added / 新增

- **macOS**: a 「减少推荐」 (reduce recommendation) right-click action on un-liked songs in 每日推荐 and 私人雷达 lists — it asks the server to swap the song out and replaces it in place. Thanks @yamakze (#84, closes #74).
- **macOS**：每日推荐 / 私人雷达 列表里,未收藏歌曲的右键菜单新增「减少推荐」——会请求服务端替换该歌曲并就地替换。感谢 @yamakze（#84，关闭 #74）。

### Fixed / 修复

- **iOS**: the lock screen and Dynamic Island Now Playing controls show previous/next track again instead of back-15s/forward-15s. Registering the ±15s skip commands (added for CarPlay in 0.3.15) made iOS pick the podcast-style skip layout system-wide and hid the track buttons; those commands are removed, so previous/next are the media buttons everywhere (CarPlay included). (#83, #87)
- **iOS**：锁屏与灵动岛的「正在播放」控制重新显示上一首 / 下一首，而不是后退 15 秒 / 前进 15 秒。此前为 CarPlay 注册的 ±15 秒快进快退命令（0.3.15 引入）让 iOS 在全局采用了播客式布局、把切歌按钮挤掉了；现已移除这两个命令，上一首 / 下一首恢复为各处（含 CarPlay）的系统媒体按钮。（#83、#87）
- **macOS**: the search results page no longer shows a second, empty system search box on top of the toolbar search field — the page's `.searchable` bar is now iOS-only. Thanks @yamakze (#90, closes #89).
- **macOS**：搜索结果页不再在工具栏搜索框之外多出一个空的系统搜索框——结果页的 `.searchable` 搜索栏改为仅 iOS 使用。感谢 @yamakze（#90，关闭 #89）。

## 0.3.16 - 2026-09-03

### Added / 新增

- **iOS**: CarPlay Now Playing gains a working Up Next button — tapping it pushes the live playback queue (current track pinned on top, up to 300 upcoming rows), and picking a row jumps straight to that track. Outside FM mode the button row also gains 随机 and 循环 controls whose icons track `shuffleEnabled` / `repeatMode`, and the album-artist button opens the current track's album (falling back to its first artist for cloud-disk tracks with no album). Thanks @MikeChongCan (#54).
- **iOS**：CarPlay Now Playing 的「播放队列」按钮现在可用——点击弹出实时播放队列（当前曲目置顶，最多 300 条待播），点任意一行直接跳转播放。非 FM 模式下按钮区新增 随机 / 循环 控件，图标跟随 `shuffleEnabled` 与 `repeatMode` 变化；专辑歌手按钮可跳转当前曲目的专辑（云盘歌曲等无专辑信息时回退到第一位歌手）。感谢 @MikeChongCan（#54）。
- **Build**: `make configure` / `make configure-carplay` select which capabilities the iOS build ships with, plus `make build` / `test` / `app` / `project` wrappers. Run `make` for the list. (#54)
- **Build**：新增 `make configure` / `make configure-carplay` 切换 iOS 构建包含的能力，另有 `make build` / `test` / `app` / `project` 等封装。执行 `make` 查看全部目标。（#54）

### Changed / 变更

- **iOS**: CarPlay is now excluded from the default build entirely, not just left unsigned — `UISupportsCarPlay` and the `CPTemplateApplicationSceneSessionRoleApplication` scene declaration have moved out of `ios/Config/Info.plist` and are injected, together with the `com.apple.developer.carplay-audio` entitlement, only by `make configure-carplay`. The overlay is written to untracked files and never touches the Xcode project, so enabling CarPlay leaves the working tree clean. Replaces the previous "uncomment `KumoneIOS.entitlements.example` by hand" flow. (#54)
- **iOS**：CarPlay 现在从默认构建中完全移除，而不只是不签名——`UISupportsCarPlay` 与 `CPTemplateApplicationSceneSessionRoleApplication` scene 声明已移出 `ios/Config/Info.plist`，与 `com.apple.developer.carplay-audio` entitlement 一起，仅由 `make configure-carplay` 注入。覆盖文件均不纳入 git 且完全不改动 Xcode 工程，开启 CarPlay 后工作区依然干净。取代原先手动取消注释 `KumoneIOS.entitlements.example` 的流程。（#54）

### Fixed / 修复

- **iOS**: the in-app updater now saves the downloaded IPA into the app's Documents folder — findable in the Files app under On My iPhone ▸ Kumone (the app now enables file sharing) — and opens a share sheet so it can be saved or handed straight to a signing tool (全能签 / ESign / AltStore …), instead of only offering an export dialog that left users unable to locate the file. (#73, #50)
- **iOS**：应用内更新现在会把下载的 IPA 保存到 App 的 Documents 目录——可在「文件」App ▸ 我的 iPhone ▸ Kumone 里找到（已开启文件共享）——并弹出分享面板，可保存或直接导入签名工具（全能签 / ESign / AltStore 等），不再是之前那种让人找不到文件的导出弹窗。（#73，#50）

## 0.3.15 - 2026-09-03

### Added / 新增

- **iOS**: CarPlay support — strict 4-tab mirror of the App's main UI (推荐 / 精选 / 漫游 / 我的): 推荐 tab exposes 每日推荐 / 推荐歌单 / 雷达歌单 / 排行榜 / 新碟上架 / 推荐歌手; 精选 tab exposes 精品 / 热门 / 排行榜 / 官方 / 华语; 漫游 tab is a single start/skip row; 我的 tab exposes 我的音乐 (with 每日推荐 / 最近播放 / 音乐云盘 / 我喜欢的音乐) + 创建的歌单 + 收藏的歌单. Now Playing gains a 喜欢 button (always on) and a 不喜欢 / trash button (FM mode only, matching the App's FMView); ±15s skip, shuffle, and repeat commands also route through CarPlay's Now Playing buttons. CarPlay is opt-in and off by default (the audio entitlement stays commented until Apple approval). Thanks @zlfyuan (#69).
- **iOS**：新增 CarPlay 支持——严格对齐 App 主界面的 4 个 Tab（推荐 / 精选 / 漫游 / 我的）：推荐 tab 含 每日推荐 / 推荐歌单 / 雷达歌单 / 排行榜 / 新碟上架 / 推荐歌手；精选 tab 含 精品 / 热门 / 排行榜 / 官方 / 华语；漫游 tab 单按钮开始/换一首；我的 tab 含 我的音乐（含每日推荐 / 最近播放 / 音乐云盘 / 我喜欢的音乐）+ 创建的歌单 + 收藏的歌单。Now Playing 新增 喜欢按钮（始终可用）和 trash / 不喜欢按钮（仅在 FM 模式显示，对齐 App FMView）；±15秒快进快退、随机、循环按钮均已接通。CarPlay 默认关闭、需手动启用（音频授权在获批前保持注释）。感谢 @zlfyuan（#69）。

### Fixed / 修复

- **iOS**: CarPlay 漫游 tab now reflects the live playback state — a "正在漫游" row surfaces the currently playing track while FM is on, the action button toggles 换一首 / 继续漫游 with the actual isPlaying value, and the tab no longer restarts FM when paused. The CarPlay connector now subscribes to both `$isFMMode` and `$isPlaying` so the FM template refreshes whenever playback state changes.
- **iOS**：CarPlay 漫游 tab 现在会同步播放状态：FM 模式下显示"正在漫游"行（当前曲目），操作按钮随 `isPlaying` 在"换一首 / 继续漫游"之间切换，FM 暂停时点击按钮是继续而不是重启 FM。CarPlay 连接器同时订阅 `$isFMMode` 和 `$isPlaying`，播放状态变化时刷新 FM 模板。
- **iOS**: the `com.apple.developer.carplay-audio` entitlement is now left commented in `ios/Config/KumoneIOS.entitlements` by default, and a ready-to-copy template is added at `ios/Config/KumoneIOS.entitlements.example`. CarPlay activation requires the [Apple CarPlay audio capability](https://developer.apple.com/contact/carplay/) which most developer accounts are not granted; leaving the entitlement on without approval breaks real-device builds with `Entitlement ... not found and could not be included in profile`. CarPlay code and Info.plist scene configuration remain in place — once Apple approval lands, just uncomment and re-sign. README updated with the enable steps.
- **iOS**：`com.apple.developer.carplay-audio` 在 `ios/Config/KumoneIOS.entitlements` 中默认改为注释状态，并新增模板文件 `ios/Config/KumoneIOS.entitlements.example`。CarPlay 激活需要 [Apple CarPlay 音频能力](https://developer.apple.com/contact/carplay/)，多数开发者账号不会被授予；未授权时打开会导致真机签名失败（`Entitlement ... not found and could not be included in profile`）。CarPlay 实现代码与 Info.plist scene 配置保持不变——拿到 Apple 授权后取消注释重新签名即可。README 同步更新启用步骤。
- **iOS**: fixed the app launching in letterboxed compatibility mode (black bars, oversized UI) on some devices such as iPhone 15 Pro Max — the launch screen was emitted as a malformed nested `UILaunchScreen`; it is now declared flat and correctly, so the app renders at native full-screen resolution. (#71)
- **iOS**：修复部分设备（如 iPhone 15 Pro Max）以信箱模式（黑边、界面放大）启动的问题——此前 `UILaunchScreen` 被生成为嵌套的错误结构，现改为正确的扁平声明，应用按原生全屏分辨率渲染。（#71）
- **iOS**: playlist cover cards on 推荐 / 精选 no longer misalign vertically when titles wrap to two lines — the play-count badge and hover button are now overlays that don't affect the cover's layout size. Thanks @sld272 (#68).
- **iOS**：推荐 / 精选 的歌单封面卡片在标题换行时不再上下错位——播放量徽标与悬浮按钮改为不参与封面尺寸计算的 overlay。感谢 @sld272（#68）。
- **iPadOS**: Settings and Search are now reachable on iPad — gear + magnifier entries in the sidebar footer. The iPad layout previously had no Settings entry (so audio quality etc. couldn't be changed) and no working search. (#67, #59)
- **iPadOS**：iPad 现在可以打开设置和搜索——侧栏底部新增齿轮与放大镜入口。此前 iPad 布局没有设置入口（音质等无法切换）、也没有可用的搜索。（#67，#59）
- **iPadOS**: the landscape now-playing page no longer stretches its two columns edge-to-edge (cramped on the left, a wide blank gutter on the right) — the content band is capped and centred. (#62)
- **iPadOS**：横屏播放页不再把两栏铺满整个宽度（左侧拥挤、右侧大片留白）——内容区域现在限制最大宽度并居中。（#62）
- **macOS**: closing the main window (Cmd+W / red button) now hides it instead of destroying the scene, so the Dock icon always brings it back; also covers reopening after minimize and fronting the window when it is hidden behind others. Regression from the #52 single-window change. (#60, #63, #66, #70)
- **macOS**：用 Cmd+W / 红灯关闭主窗口时改为隐藏而非销毁场景，点击 Dock 图标始终能重新唤出；同时覆盖最小化后重开、以及窗口被其他窗口盖住时的前置。此为 #52 单窗口改动引入的回归。（#60、#63、#66、#70）

### Improved / 改进

- **iOS**: in the immersive now-playing page, tapping the small top-left cover while lyrics (or the queue) are shown collapses back to the full artwork — matching Apple Music. (#50)
- **iOS**：沉浸播放页在显示歌词（或队列）时，点击左上角的小封面即可收起、回到大封面视图，与 Apple Music 一致。（#50）
- **iOS**: detail-page loading skeletons unified, the FM (漫游) page scales responsively on small/landscape screens, immersive-lyrics scroll & scale are smoother, and floating player-bar / tab-bar clearance is computed more accurately. Thanks @fanyuexiang (#65).
- **iOS**：详情页加载骨架统一、FM（漫游）页在小屏/横屏自适应缩放、沉浸歌词滚动与缩放更顺滑、底部播放条 / tab bar 留白计算更准确。感谢 @fanyuexiang（#65）。

## 0.3.14 - 2026-08-29

### Added / 新增

- **iOS + macOS**: a retro vinyl record-player now-playing mode (黑胶模式) — programmatic vinyl + tonearm with swipe-to-switch. Opt in from Settings (the default stays 沉浸模式). Thanks @MikeChongCan (#55).
- **iOS + macOS**：新增黑胶唱片播放页模式（黑胶模式）——矢量唱片 + 唱臂，可滑动切换。默认仍是沉浸模式，可在设置中选择。感谢 @MikeChongCan（#55）。
- **macOS**: a "桌面歌词水平居中" toggle that locks the floating lyric capsule to the horizontal centre of the screen (vertical drag still works). (#48)
- **macOS**：新增「桌面歌词水平居中」开关，可把悬浮歌词锁定在屏幕水平中央（仍可上下拖动）。（#48）

### Fixed / 修复

- **macOS**: the desktop-lyrics button in the player bar now reflects its on/off state — it read the setting directly and never re-rendered when toggled. (#48)
- **macOS**：播放条上的桌面歌词按钮现在会正确反映开/关状态——之前直接读取设置、切换后不重绘，颜色卡住。（#48）

## 0.3.13 - 2026-08-29

### Added / 新增

- **iOS + macOS**: furigana (振假名) shown over the kanji in Japanese lyrics, composing with the karaoke wipe; romaji sokuon and some dictionary readings corrected; a 3-way 歌词注音 setting (无 / 罗马音 / 振假名). Desktop lyrics now show the annotation too (closes #45). Thanks @xyspg (#53, follow-up on #25).
- **iOS + macOS**：日文歌词汉字上方显示振假名（与逐字高亮叠加）；修正罗马音促音与部分词典读音；歌词注音改为三档设置（无 / 罗马音 / 振假名）；桌面歌词也会显示注音（修复 #45）。感谢 @xyspg（#53，#25 的后续）。

### Fixed / 修复

- **macOS**: the app launches a single main window instead of two overlapping ones, and reopens correctly from the Dock — the scene is now a single-instance `Window`. Thanks @baisensenseng (#52, fixes #58).
- **macOS**：应用启动只创建单个主窗口（不再出现两个重叠窗口），并能正确从 Dock 重开——场景改为单实例 `Window`。感谢 @baisensenseng（#52，修复 #58）。
- **iOS**: the mini-player cover no longer reloads/flashes each time you switch tabs — `CachedAsyncImage` seeds from the in-memory cache synchronously. (#46)
- **iOS**：切换 TabBar 时底部播放栏封面不再重新加载/闪烁——图片会同步从内存缓存取用。（#46）
- **iOS**: the now-playing zoom transition anchors on the mini player again instead of the screen centre (a regression from the #35 idle-platter fix). (#57)
- **iOS**：进入/退出播放页的 zoom 转场重新以迷你播放器为锚点（此前退化为屏幕中央，是 #35 修复引入的回归）。（#57）

### Improved / 改进

- **iOS**: the 精选 / 搜索 / 收藏 card lists now show two columns on iPhone (like 推荐), instead of one. (#47)
- **iOS**：精选 / 搜索 / 收藏 的卡片列表在 iPhone 上改为两列显示（与推荐一致），不再是单列。（#47）

## 0.3.12 - 2026-08-27

### Improved / 改进

- **iOS + macOS**: stronger contrast for karaoke (逐字) lyrics — unsung characters are dimmer, so the word-by-word highlight is more obvious. Only songs that have verbatim (`yrc`) lyrics show it; others keep line-level highlighting.
- **iOS + macOS**：逐字歌词（卡拉OK）对比度加强——未唱的字更暗，逐字高亮更明显。仅对有逐字歌词（`yrc`）的歌曲生效，其余保持整行高亮。

## 0.3.11 - 2026-08-27

### Added / 新增

- Karaoke (word-by-word) lyrics: when a song has verbatim (`yrc`) lyrics, the active line highlights character by character — sung characters bright, the current one fading in, the rest dim — synced live to playback. Songs without verbatim lyrics keep line-level highlighting. New setting 逐字歌词（卡拉OK）, on by default.
- 逐字歌词（卡拉OK）：当歌曲有逐字歌词（`yrc`）时，当前行会逐字高亮——已唱的字亮、正在唱的字渐亮、未唱的字暗——实时跟随播放。没有逐字歌词的歌曲保持整行高亮。设置新增「逐字歌词（卡拉OK）」，默认开启。

### Fixed / 修复

- iOS: turning off "启动时自动检查更新" now actually stops the launch update sheet — the 0.3.9 toggle's iOS gate had silently not been applied. (#42)
- iOS：关闭「启动时自动检查更新」现在真的会停掉启动时的更新弹窗——0.3.9 那个开关的 iOS 侧判断此前未生效。（#42）

## 0.3.10 - 2026-08-27

### Added / 新增

- iOS: an opt-in concise now-playing mode (简洁模式) alongside classic and immersive — focused artwork/lyrics/controls, tap-to-switch, draggable lyrics with seek, a half-screen queue, and an AirPlay entry. Default is unchanged (immersive). Thanks @AL-Pinecore (#41).
- iOS：新增可选的「简洁模式」播放页（与经典/沉浸并列）——聚焦的封面/歌词/控制、点击切换、可拖动歌词并跳转、半屏队列、AirPlay 入口。默认仍是沉浸模式。感谢 @AL-Pinecore（#41）。
- The four playing-indicator bars are now driven by the real audio spectrum (via MTAudioProcessingTap, with per-band adaptive windows); sources without a tappable stream keep the previous sine-wave animation. Thanks @XerWandeRer (#39, revisits #14).
- 「正在播放」那一行的四根柱子现在由真实音频频谱驱动（MTAudioProcessingTap，每频段自适应窗口）；无法挂载 tap 的音源保持原有的正弦波动画。感谢 @XerWandeRer（#39，重启 #14）。

### Fixed / 修复

- iOS 26: an empty translucent block no longer appears above the tab bar when nothing is playing — the mini-player accessory was always attached; it is now attached only when there is a current track. (#35)
- iOS 26：无歌曲播放时，Tab Bar 上方不再出现一个空的半透明块——迷你播放器的系统配件此前一直挂载，现在仅在有当前歌曲时才挂载。（#35）

## 0.3.9 - 2026-08-27

### Added / 新增

- Settings → 更新: a "启动时自动检查更新" toggle. Off suppresses the launch update sheet on iOS and disables Sparkle's scheduled checks on macOS; manual check still works. (#42)
- 设置 → 更新：新增「启动时自动检查更新」开关。关闭后 iOS 启动不再自动弹更新提示、macOS 停用 Sparkle 定时检查；仍可手动检查。（#42）

### Fixed / 修复

- macOS: clicking the Dock icon reopens the main window after it was closed (e.g. while desktop lyrics keeps the app running). Thanks @kitiho (#34, fixes #30).
- macOS：主窗口关闭后（例如桌面歌词让 App 常驻时）点击 Dock 图标可重新打开主窗口。感谢 @kitiho（#34，修复 #30）。
- iOS #31: the bottom mini-player text no longer turns white/unreadable after entering search — the accessory's colour scheme is pinned to the app appearance.
- iOS #31：进入搜索后底部迷你播放条文字不再变白看不清——已把该控件的配色方案固定为 App 外观。
- iOS #37: the volume slider in the now-playing page works again — a nested GeometryReader was silently swallowing the drag.
- iOS #37：播放页的音量滑轨恢复可用——此前一个嵌套的 GeometryReader 把拖动吞掉了。
- 最近播放（最近一周）now records plays: the client was sending only the `play` weblog and never the `startplay` one that writes the recent-plays list. Thanks @fanyuexiang for the root cause (#33).
- 最近播放（最近一周）现在能记录了：客户端此前只发了 `play` 打卡、从未发写入「最近播放」列表的 `startplay`。感谢 @fanyuexiang 的根因分析（#33）。
- Gray-track unblock tries 酷狗 before 酷我 — 酷我 increasingly returns a "请在酷我音乐APP播放" promo clip instead of the song, so it is now the last resort. (#44)
- 灰色歌曲解锁改为先试酷狗再试酷我——酷我越来越多返回「请在酷我音乐APP播放」的提示音而非歌曲，现降为最后备选。（#44）

### Improved / 改进

- Performance: an idle, loaded home page no longer burns ~16% CPU. MarqueeText now animates a render-server CATextLayer instead of a forever SwiftUI animation; the active lyric line is computed once and published only on change; shelves use LazyHStack. Thanks @XerWandeRer (#38).
- 性能：静止的首页不再持续占用约 16% CPU。跑马灯改为在 render server 侧的 CATextLayer 上做动画（不再是永不停止的 SwiftUI 动画）；当前歌词行集中计算、仅在换行时广播；货架改用 LazyHStack。感谢 @XerWandeRer（#38）。
- iOS: best-effort now-playing hardening (declare the media session as audio) for the "can't tap back into the app from the system Now Playing / Dynamic Island" reports, which otherwise look like an iOS 26/27-beta issue. (#36, #40)
- iOS：对「无法从系统正在播放 / 灵动岛点回 App」的问题做了尽力而为的加固（声明媒体会话为音频）；该问题很可能是 iOS 26/27 beta 的系统问题。（#36、#40）
- CI: releases can auto-bump the Homebrew cask (guarded so a missing token can't fail a release). Thanks @Goooler (#43).
- CI：发布可自动提交 Homebrew cask 版本更新（已加保护，缺 token 也不会让发布失败）。感谢 @Goooler（#43）。

## 0.3.8 - 2026-08-25

### Fixed / 修复

- macOS / iPad: after opening a card from the Home page (每日推荐, a playlist, album or artist), the sidebar looked stuck — tapping another section did nothing until you pressed Back. Those cards used closure-based `NavigationLink`s, whose pushes live in the stack's internal state rather than the bound `NavigationPath`, so the sidebar's path reset couldn't pop them (and an `.id()` reset does not work inside `NavigationSplitView` — verified on device). The Home cards now use value-based navigation, which the existing sidebar-switch reset clears correctly. (#29)
- macOS / iPad：从推荐页打开卡片（每日推荐、歌单、专辑、歌手）后，侧边栏看起来卡住——点其他分区没反应，必须先点返回。这些卡片用的是闭包式 `NavigationLink`，其压栈存在于导航栈内部状态、而非绑定的 `NavigationPath`，所以侧边栏的 path 重置弹不掉它们（而 `.id()` 重置在 `NavigationSplitView` 里无效——已在真机验证）。推荐页卡片改为值驱动导航，配合现有的侧边栏切换重置即可正确清空。（#29）

## 0.3.7 - 2026-08-25

### Fixed / 修复

- iOS 16/17: tapping the mini player did nothing — the full-screen Now Playing page never appeared. The pre-iOS-18 presentation matched the page's geometry to the mini player bar (`matchedGeometryEffect(.frame, isSource: false)`), which shrank the whole page to bar size. It now presents full-screen with a bottom slide-up (matching the pull-down-to-dismiss); iOS 18+ keeps its zoom transition. (#28, regression from #27)
- iOS 16/17：点击迷你播放条没有任何反应——全屏播放页始终弹不出来。iOS 18 以下的呈现用 `matchedGeometryEffect(.frame, isSource: false)` 把播放页的尺寸匹配到了迷你播放条，导致整页被压缩成播放条大小。现在改为全屏呈现 + 底部上滑动画（与下拉关闭方向一致）；iOS 18+ 仍保留 zoom 转场。（#28，#27 引入的回归）

## 0.3.6 - 2026-08-25

### Added / 新增

- iOS: immersive iPhone Now Playing — compact track header, synced lyrics, artwork and queue, with pull-to-dismiss and a spatial transition from the mini player (zoom on iOS 18+, matched-geometry below). A new Settings → Appearance toggle switches between the immersive and classic layouts (immersive by default). macOS is unchanged. Thanks @miloquinn (#27).
- iOS：iPhone 沉浸式播放页——紧凑信息栏、同步歌词、封面与播放队列，支持下拉关闭以及从迷你播放器进入的空间转场（iOS 18+ 用 zoom，更低版本用 matched-geometry）。设置 → 外观新增开关可在沉浸式与经典布局间切换（默认沉浸式）。macOS 不变。感谢 @miloquinn（#27）。
- iOS 26: a Liquid Glass mini player rendered as the system `tabViewBottomAccessory` — it collapses into an inline layout together with the tab bar when the list scrolls down; iOS 16–25 keep the existing custom glass bar. Thanks @miloquinn (#27).
- iOS 26：迷你播放器改用系统 `tabViewBottomAccessory` 的液态玻璃样式——列表下滑时随 Tab Bar 收纳为行内样式；iOS 16–25 继续使用现有的自定义玻璃条。感谢 @miloquinn（#27）。

### Improved / 改进

- iOS: refined the compact track list — larger artwork and row height, clearer title/artist/duration hierarchy, track numbers hidden in compact layouts, and playback state shown over the artwork; Dynamic Type preserved. Thanks @miloquinn (#27).
- iOS：精修紧凑歌曲列表——更大的封面与行高、更清晰的标题/歌手/时长层级、紧凑布局隐藏序号、封面上显示播放状态；保留动态字体适配。感谢 @miloquinn（#27）。

## 0.3.5 - 2026-08-25

### Added / 新增

- Dock menu (right-click the Dock icon): play/pause, next, previous, shuffle, a repeat submenu, and the last six places playback started from — playlists, albums, artists, daily recommendations, cloud disk, the play-record list, heartbeat mode and personal FM. Picking one reloads it and plays; heartbeat mode and personal FM are regenerated rather than resumed, since neither is a fixed list. Thanks @XerWandeRer (#24).
- Dock 菜单（右键 Dock 图标）：播放/暂停、下一首、上一首、随机播放、循环模式子菜单，以及最近播放过的 6 个来源——歌单、专辑、歌手、每日推荐、音乐云盘、最近播放、心动模式、私人漫游。点击即重新载入并播放；心动模式与私人漫游会重新生成而非恢复原队列，因为它们本就不是固定歌单。感谢 @XerWandeRer（#24）。
- Romaji above Japanese lyrics (romaji / original / translation) on the full-screen now-playing lyrics and the side lyrics panel. The hand-checked `romalrc` is used when present, otherwise an offline system transcription fills the gaps; Japanese-only, off by default (Settings → Appearance). Thanks @XerWandeRer (#25).
- 日文歌词上方显示罗马音（罗马音 / 原文 / 翻译），覆盖全屏播放页大歌词与右侧歌词面板。有人工校对的 `romalrc` 时优先使用，缺失时用系统离线转写兜底；仅日文歌触发，默认关闭（设置 → 外观）。感谢 @XerWandeRer（#25）。

### Fixed / 修复

- macOS: the window no longer grows by the sidebar's width every time the immersive now-playing page is dismissed. The window minimum was a SwiftUI content constraint, so while the now-playing page collapsed the sidebar the whole 1020pt minimum landed on the detail column; restoring the sidebar then forced the window to 1248pt. The minimum is now reduced by the sidebar width while it is collapsed. Thanks @XerWandeRer (#23, the real fix for #19).
- macOS：退出沉浸式播放页时窗口不再每次都变宽一个侧边栏的宽度。窗口最小宽度原本是 SwiftUI 内容约束，播放页折叠侧边栏时 1020pt 下限全落在详情列上，恢复侧边栏后被撑到 1248pt；现在折叠期间会减去侧边栏宽度。感谢 @XerWandeRer（#23，真正修复 #19）。
- macOS: the immersive now-playing page no longer leaves a toolbar's worth of empty space at the top — the toolbar is hidden there but SwiftUI kept reserving its safe area, pushing the close button ~68pt down. The button insets are also even now (20pt both edges). Thanks @XerWandeRer (#24).
- macOS：沉浸式播放页顶部不再多出一个工具栏高度的空白——该页隐藏了工具栏，但 SwiftUI 仍为其保留安全区域，把收起按钮推到距顶部约 68pt；按钮四边间距也统一为 20pt。感谢 @XerWandeRer（#24）。

## 0.3.4 - 2026-08-25

### Fixed / 修复

- Now Playing screen was misaligned on iPhone whenever a track was playing — content and the top-right lyrics button spilled off the right edge. The transport-control row was a fixed-width `HStack`; with the like button present it summed to ~430pt, wider than any iPhone, so it overflowed and stretched the whole layout (and its corner overlays) past the screen edge. Controls now lay out in equal-width slots that fit any device, and the page is pinned to the screen width. (#22)
- 播放界面在有歌曲播放时于 iPhone 上错位——内容和右上角歌词按钮溢出到屏幕右侧之外。底部控制条原本是固定宽度的 `HStack`，加上「喜欢」按钮后总宽约 430pt、比任何 iPhone 都宽，于是溢出并把整个布局（含四角浮层）撑到屏幕之外。现在控制按钮按等宽均分排布，可适配任意机型，并将页面钉定到屏幕宽度。（#22）

## 0.3.3 - 2026-08-25

### Improved / 改进

- iOS 16–25 glass tab bar rebuilt to match Telegram's Liquid Glass bar 1:1 (studied from telegram-ios `TabBarComponent` / `LiquidLensView`): the selection is a bar-height capsule using Telegram's own faint tint — a subtle darkening in light, a subtle lightening in dark — instead of a bright chip, and unselected items use an 80%-black filled icon + 10pt label. The pill is now **interactive**: drag it and it tracks your finger, switching tabs live and settling with a spring on release; a tap slides it there.
- iOS 16–25 玻璃 Tab Bar 按 Telegram 的 Liquid Glass 栏 1:1 重制（参照 telegram-ios 的 `TabBarComponent` / `LiquidLensView`）：选中块改为与栏等高的胶囊、采用 Telegram 同款的淡淡着色（浅色下轻微压暗、深色下轻微提亮），不再是过亮的方块；未选中项用 80% 黑的填充图标 + 10pt 文字。选中滑块现在**可交互**：拖动它会跟随手指在标签间滑动、实时切换页面，松手后以弹簧动画归位；点按则滑动过去。

## 0.3.2 - 2026-08-25

### Fixed / 修复

- iOS in-app update no longer tries to "detect" TrollStore. The previous detection (via `canOpenURL` / `LSApplicationProxy`) gave false negatives — reporting "TrollStore not detected" on devices that clearly had it and had URL schemes enabled. Following Dopamine, the update sheet now always offers a one-tap **自动安装（TrollStore）** that fires `apple-magnifier://install?url=…` directly (`open` needs no scheme whitelisting), with a manual **下载 IPA** fallback for other sideloaders.
- iOS 应用内更新不再「检测」TrollStore。之前用 `canOpenURL` / `LSApplicationProxy` 检测会误判——明明装了巨魔、也开了 URL Scheme，却提示「未检测到 TrollStore」。参照 Dopamine，更新弹窗现在始终提供一键 **自动安装（TrollStore）**，直接唤起 `apple-magnifier://install?url=…`（`open` 无需 scheme 白名单），并保留 **下载 IPA** 手动侧载入口。

### Improved / 改进

- iOS 16–25 glass tab bar now matches the iOS 26 native Liquid Glass bar 1:1: a near-full-width frosted capsule, filled primary-colour icons (accent on the selected tab), and a subtle sliding lighter-glass pill — replacing the earlier bright, oversized chip and washed-out grey icons.
- iOS 16–25 玻璃 Tab Bar 现在与 iOS 26 原生 Liquid Glass 栏 1:1 对齐：接近满宽的磨砂胶囊、填充的主色图标（选中项为强调色）、低调滑动的浅玻璃选中块——取代之前过亮过大的方块与灰扁的图标。

## 0.3.1 - 2026-08-25

### Fixed / 修复

- iOS 16–25: removed the duplicate system tab bar that was showing behind the glass tab bar. The pre-26 layout no longer hosts a `TabView` (each tab is a persistent `NavigationStack` shown/hidden in place), so there is now exactly one tab bar.
- iOS 16–25：修复玻璃 Tab Bar 背后还叠着一个系统原生 Tab Bar 的问题。26 以下的布局不再使用 `TabView`（每个标签为常驻的 `NavigationStack`，就地显隐），现在只有一个 Tab Bar。

### Improved / 改进

- iOS 16–25 glass tab bar: the selected tab now sits on a brighter, dimensional glass chip — a Telegram-style continuous-rounded squircle with a specular highlight, hairline rim, and soft shadow — that clearly lifts off the bar, instead of the previous flat wash.
- iOS 16–25 玻璃 Tab Bar：选中项改为更明亮、有立体感的玻璃方块——Telegram 风格的连续圆角方块，带高光、细描边与柔和投影——明显浮于栏面，不再是之前扁平的一层。

## 0.2.8 - 2026-08-25

### Added / 新增

- AirPlay: the now-playing page (and the macOS player bar) gain a system route picker for sending audio to AirPlay / Bluetooth devices; playback is audio-only, so it routes sound instead of mirroring the screen (#20)
- AirPlay：播放页（及 macOS 播放条）新增系统输出设备选择器，可将音频投送到 AirPlay / 蓝牙设备；由于是纯音频播放，只路由声音而非镜像屏幕（#20）

## 0.3.0 - 2026-08-25

### Added / 新增

- iOS 16 support: the minimum iOS version is lowered from 17 to 16 (iPhone 8 / X and later). The Observation-based state layer was rewritten to classic `ObservableObject`, with the high-frequency playback position split into its own `PlaybackClock` so only the scrubbers and lyrics re-render per tick — everything else is unaffected. macOS behavior is unchanged.
- Liquid Glass tab bar on iOS: iOS 26+ uses the native glass tab bar; iOS 16–25 gets a Telegram-style simulated glass bar (blurred material capsule with an edge highlight, hairline rim, and soft shadow).
- iOS 16 支持：最低 iOS 版本从 17 降到 16（iPhone 8 / X 及之后机型）。基于 Observation 的状态层重写为经典 `ObservableObject`，并把高频播放进度拆到独立的 `PlaybackClock`，每秒跳动只重绘进度条与歌词，其余视图不受影响；macOS 行为不变。
- iOS 玻璃 Tab Bar：iOS 26+ 使用系统原生玻璃 Tab Bar；iOS 16–25 使用 Telegram 风格的仿制玻璃（材质模糊胶囊 + 边缘高光 + 细描边 + 柔和投影）。

### Improved / 改进

- Redesigned the phone-code login form (rounded card-style input rows) and added a notice that SMS login may be blocked by risk control — QR sign-in is recommended.
- 重新设计手机验证码登录表单（圆角卡片式输入行），并提示短信登录可能被风控拦截、推荐使用扫码登录。

## 0.2.7 - 2026-08-25

### Added / 新增

- iOS in-app auto-update for TrollStore devices (Dopamine-style): checks GitHub on launch and from Settings → About → Check for Updates, shows a circular download-progress ring, and hands the IPA to TrollStore via `apple-magnifier://install?url=` for one-tap install; plain sideloads fall back to opening the release page (README documents the TrollStore requirement)
- iOS 应用内自动更新（针对 TrollStore / 巨魔设备，参考 Dopamine）：启动时与「设置 → 关于 → 检查更新」查询 GitHub，带圆环下载进度，并通过 `apple-magnifier://install?url=` 移交 TrollStore 一键安装；普通侧载则降级为打开发布页（README 已注明仅限 TrollStore）

## 0.2.6 - 2026-08-25

### Fixed / 修复

- SMS login called endpoints that do not exist (`/sms/sendcode`, `/login/cellphone`); now uses the real ones from upstream — `/api/sms/captcha/sent` and `/api/w/login/cellphone` — with the required fields
- iOS: opening an album/artist from Collections misrouted (went back to Collections, showed the target only after going back) — library navigation is now fully value-based (#13)
- Gray-track unblocking was fully broken on iOS: the App Transport Security cleartext exception was set via a nonexistent build setting and never shipped, so the HTTP third-party sources were blocked; ATS now ships correctly and Kuwo/Kugou use HTTPS where possible (#15)
- The now-playing page merged shuffle and repeat into one button, making it impossible to turn shuffle on; they are now separate controls (#18)
- macOS: Home/Explore content no longer widens after closing the now-playing page (#19, contributed by @baisensenseng)
- 短信登录调用了不存在的接口（`/sms/sendcode`、`/login/cellphone`）；现改为上游实际使用的 `/api/sms/captcha/sent` 与 `/api/w/login/cellphone`，并带上必需字段
- iOS：从「我的收藏」点开专辑/歌手会路由错乱（先回到收藏页、返回后才显示目标）—— 音乐库导航现已全部改为值式路由（#13）
- iOS 灰色歌曲解锁完全失效：App Transport Security 明文例外被写成了不存在的构建设置、从未生效，导致 HTTP 第三方音源被拦；现 ATS 正确打包，酷我 / 酷狗尽量走 HTTPS（#15）
- 播放页把随机和循环合并成了一个按钮，导致无法开启随机播放；现拆为两个独立控制（#18）
- macOS：关闭播放页后首页/精选内容不再变宽（#19，由 @baisensenseng 贡献）

## 0.2.5 - 2026-08-23

### Added / 新增

- Phone number + SMS code login, alongside QR (single-device iOS users no longer need a second phone) (#10)
- QR login survives app switching: polling tolerates background network errors and resumes when you return — screenshot the QR, scan it from your photo library in the official app, come back (#10)
- iOS: Settings → About → Check for Updates looks up the latest GitHub release and links to it; README documents sideload install and update (#9)
- 手机号 + 短信验证码登录，与扫码并列（iOS 单设备用户不再需要第二台手机）（#10）
- 扫码登录支持切换 App：轮询容忍后台断网并在回到前台时续上 —— 截图二维码、去官方 App 相册识别、再回来即可（#10）
- iOS：设置 → 关于 → 检查更新 会查询 GitHub 最新版本并给出下载链接；README 补充侧载安装与更新说明（#9）

### Fixed / 修复

- The last song of a list (e.g. Daily Recommendations) could be hidden behind the player bar; pages now reserve the clearance explicitly instead of relying on safe-area padding, which was unreliable inside navigation stacks (#12)
- Hovering the feature cards / shelf cards on Home no longer clips the enlarged card at the top and bottom (#11)
- 列表最后一首（如每日推荐）可能被播放条遮住的问题；页面改为显式预留净空，不再依赖导航栈内不可靠的安全区内边距（#12）
- 首页功能卡片 / 货架卡片 hover 放大时上下不再被裁切（#11）

## 0.2.4 - 2026-08-23

### Improved / 改进

- The iOS deployment target is lowered from 18.0 to 17.0 (iPhone XS and later); iOS 18-only APIs now have iOS 17 fallbacks. iOS 16 is not feasible — the app's state layer is built on the Observation framework, which requires iOS 17
- iOS 最低系统要求从 18.0 降至 17.0（iPhone XS 及之后机型均可安装）；iOS 18 专属 API 已补 iOS 17 回退。iOS 16 不可行 —— 应用状态层基于 Observation 框架，其最低要求即 iOS 17

## 0.2.3 - 2026-08-22

### Fixed / 修复

- iOS playback now resumes automatically after audio interruptions (phone calls, WeChat voice messages) end; playback also pauses when headphones are unplugged
- The artwork was clipped in iPhone landscape on the now-playing page; it now scales to the display height
- Lock-screen artwork is now served at 1024px so the tap-to-fullscreen presentation engages
- iOS 音频被打断（来电、微信语音等）结束后现在会自动恢复播放；拔出耳机时自动暂停
- iPhone 横屏下播放页封面显示不全的问题；封面现随屏幕高度自适应缩放
- 锁屏封面改为 1024px 高清图，点按全屏展示可正常触发

### Added / 新增

- The compact now-playing page fills the gap between the artwork and the controls with three auto-scrolling synced lyric lines; tap them (or the top-right button) for the full lyrics page
- 紧凑播放页在封面与控制键之间新增三行自动滚动的同步歌词，点击歌词（或右上角按钮）进入全屏歌词页

## 0.2.2 - 2026-08-22

### Fixed / 修复

- The iOS app icon never showed — the icon set contained no image; the gold-spiral icon is now rendered from the shared artwork with the same composition as macOS
- The iOS Home Screen name showed "KumoneIOS" (`PRODUCT_DISPLAY_NAME` is not a real build setting); it now displays "Kumone" via `CFBundleDisplayName`
- iOS 图标一直不显示的问题（图标集里没有任何图片）；现从共享素材按 macOS 相同构图渲染金色旋涡图标
- iOS 主屏名称显示为「KumoneIOS」的问题（`PRODUCT_DISPLAY_NAME` 并非有效构建设置）；现通过 `CFBundleDisplayName` 显示为「Kumone」

### Improved / 改进

- The iOS bundle identifier is now `sb.moe.kumone`, distinct from the macOS app (whose identifier stays unchanged so Sparkle updates keep working)
- iOS 的 bundle ID 改为 `sb.moe.kumone`，与 macOS 区分（macOS 的 bundle ID 保持不变，确保 Sparkle 升级不受影响）

## 0.2.1 - 2026-08-22

### Added / 新增

- Now Playing gains a like command: the hearted state syncs with the app and can be toggled from CarPlay / Control Center contexts
- 系统 Now Playing 接入「喜欢」：红心状态与 App 内双向同步，可在 CarPlay / 控制中心相关场景切换

### Fixed / 修复

- iOS audio stopped when the app left the foreground: `INFOPLIST_KEY_UIBackgroundModes` is not a real build setting and was silently ignored, so the built Info.plist had no background-audio declaration; it now comes from a partial Info.plist merged into the generated one
- iOS 应用退到后台后音频停止的问题：`INFOPLIST_KEY_UIBackgroundModes` 并非有效构建设置、被静默忽略，构建产物缺少后台音频声明；现改由部分 Info.plist 与自动生成内容合并提供

## 0.2.0 - 2026-08-21

### Added / 新增

- iOS and iPadOS support: cross-platform core (KumoneCore), adaptive layouts for compact and regular widths, and an `ios/` app workspace (#5, contributed by @MikeChongCan)
- Every release now ships an unsigned iOS IPA alongside the macOS build (sideload with your own signing)
- The macOS build is now Universal 2 — Intel Macs are supported (#7)
- iOS 与 iPadOS 支持：跨平台核心（KumoneCore）、紧凑/常规宽度自适应布局，以及 `ios/` 应用工程（#5，由 @MikeChongCan 贡献）
- 每次发版现在会同时附带无签名的 iOS IPA（自行签名侧载）
- macOS 构建改为 Universal 2，支持 Intel Mac（#7）

### Fixed / 修复

- Toolbar availability check missed the iOS clause, breaking the iOS build against the iOS 18 target
- Player bar's bottom fade no longer bleeds over the sidebar's corner
- The iOS app-shell Xcode project was silently excluded by .gitignore; it is now reconstructed via XcodeGen (`ios/project.yml`) and checked in, with the missing launch-screen key added so the app no longer letterboxes
- The sidebar divider's resize cursor no longer leaks onto the immersive now-playing page (#6)
- 工具栏可用性判断缺少 iOS 条件，导致 iOS 18 目标编译失败的问题
- 播放条底部渐变不再溢出覆盖侧边栏底角
- iOS app 壳工程曾被 .gitignore 静默排除；现改由 XcodeGen（`ios/project.yml`）生成并入库，并补上缺失的启动屏声明，App 不再上下黑边
- 侧边栏分隔条的拖拽光标不再泄漏到沉浸播放页上（#6）

### Improved / 改进

- Player chrome clearance is now derived from shared layout constants instead of scattered magic numbers
- The Home page no longer shows a sign-in card for anonymous users; the login entry lives only in the sidebar / 我的 tab
- 播放条净空高度改由共享布局常量推导，替代分散的魔数
- 未登录时首页不再显示登录卡片，登录入口仅保留在侧边栏 / 「我的」中

## 0.1.9 - 2026-08-17

### Fixed / 修复

- Scrolling long playlists could loop endlessly around the middle and never reach the bottom — caused by nested lazy stacks fighting over height estimation; list pages now use a plain outer container with lazy rows and fixed row heights (#3)
- The player bar and lyrics/queue panels now persist across page navigation instead of re-attaching per page (#4, contributed by @sld272)
- 长歌单滚动到中部时可能无限循环、无法到达底部的问题 —— 嵌套懒加载容器的高度估算互相干扰所致；列表页改为普通外层容器 + 懒加载行 + 固定行高（#3）
- 播放条与歌词/队列面板改为跨页面持久化，不再随页面切换重新挂载（#4，由 @sld272 贡献）

## 0.1.8 - 2026-08-17

### Added / 新增

- Desktop lyrics (LyricsX-style): a floating, always-on-top lyric line with translation, toggled from the player bar or Settings; draggable with center snapping, position persisted, excluded from screenshots, visible across all Spaces and full-screen apps
- 桌面歌词（LyricsX 风格）：悬浮置顶显示当前歌词与翻译，播放条或设置中开关；可拖动（带中线磁吸）、位置持久化、不出现在截图中、所有空间与全屏应用上可见

## 0.1.7 - 2026-08-16

### Fixed / 修复

- The like button in the player bar never actually rendered — the marquee title column pushed it out of the fixed-width section; it now always shows whenever a track is loaded
- 播放条的红心按钮此前从未真正显示（跑马灯标题列把它挤出了固定宽度区域）；现在只要有歌曲加载就始终显示

### Improved / 改进

- Release notes are now structured by change category with English and Chinese stacked under each section (GitHub Releases and Sparkle update notes)
- 更新说明改为按变更分类组织，每节内英文在上、中文在下（GitHub Release 与 Sparkle 更新弹窗同步生效）

## 0.1.6 - 2026-08-16

### Improved / 改进

- The "+" button next to Created Playlists now anchors to the trailing edge aligned with the playlist rows, independent of header text length in any language
- 「创建的歌单」的加号按钮改为尾部锚定并与歌单行右缘对齐，位置不再受各语言标题长度影响

## 0.1.5 - 2026-08-16

### Added / 新增

- Radar Playlists section on Home (Personal Radar / Chinese / Western / Japanese — personalized per account)
- English localization; the app follows the system language
- 首页「雷达歌单」专区（私人雷达 / 华语 / 欧美 / 日系，按账号个性化生成）
- 英文界面，App 跟随系统语言

### Fixed / 修复

- Cloud Disk always showed "no songs" — the real API nests song data under `privateCloud`/`simpleSong` and serves numeric quota fields, which broke decoding
- 音乐云盘始终显示「没有歌曲」的问题（真实接口把歌曲数据嵌在 `privateCloud`/`simpleSong` 里、容量字段为数字，导致解码失败）

## 0.1.4 - 2026-08-16

### Fixed / 修复

- New accounts (or accounts with little listening history) got a raw decoding error on the Daily Recommendations page because the API returns `data: null`; related endpoints (Personal FM, Heartbeat Mode, Cloud Disk) hardened the same way
- 新账号或听歌历史不足时，每日推荐接口返回空数据（`data: null`）导致页面报「数据解析失败」的问题；相关接口（私人漫游、心动模式、云盘）同步加固

### Improved / 改进

- Daily Recommendations now shows a friendly empty state, and decoding errors no longer surface raw error details to the user
- 每日推荐无数据时显示友好的空状态提示；解析错误不再向用户展示原始错误详情

## 0.1.3 - 2026-08-16

### Fixed / 修复

- "Play All" on a playlist failed silently (and the player bar never appeared) when every track was gray; it now matches the track list behavior and keeps gray tracks when unblocking is enabled (#1)
- 歌单「播放全部」在整单灰色歌曲时静默失败、播放条不出现的问题（现在与列表行为一致，解锁开启时保留灰色歌曲）（#1）

### Improved / 改进

- The player bar is now always visible with a placeholder idle state, removing the first-play layout jump (#1)
- 播放条改为常驻：未播放时显示占位状态，消除首次播放时的布局跳动，也不再遮挡列表底部（#1）

## 0.1.2 - 2026-08-16

### Improved / 改进

- The window toolbar (sidebar toggle, page title, search field) is hidden while the immersive now-playing page is open
- Tightened the sidebar's leading insets for a more compact navigation and playlist list
- 沉浸播放页打开时隐藏窗口工具栏（侧边栏折叠按钮、页面标题与搜索框不再露出）
- 收紧侧边栏行的左侧留白，导航与歌单列表更紧凑

## 0.1.1 - 2026-08-16

### Fixed / 修复

- Switching back to Home from other pages jittered the sidebar and flashed skeletons (Home and Explore page state is now kept across sidebar switches, no reloading)
- 从每日推荐等页面切回推荐时，侧边栏抖动、首页闪骨架屏的问题（首页与精选的页面状态现在跨切换保留，不再重复加载）

## 0.1.0 - 2026-08-16

### Added / 新增

- First public release
- QR code login with locally persisted, auto-refreshed cookies
- Home: daily recommendations, Personal FM, Heartbeat Mode, recommended playlists, charts, new albums, recommended artists
- Explore: category playlists with infinite scrolling
- Playback: Standard to Hi-Res quality, shuffle / repeat, play queue, gray track detection with third-party source unblocking
- Immersive now-playing page: artwork-tinted gradient backdrop with large synced lyrics
- Library: liked songs, playlists, albums, artists, recently played, cloud disk
- Search: aggregate / songs / artists / albums / playlists
- System integration: media keys, Control Center Now Playing, scrobbling
- Built-in Sparkle automatic updates
- 首个公开版本
- 扫码登录，Cookie 本地持久化、自动续期
- 推荐页：每日推荐、私人漫游、心动模式、推荐歌单、排行榜、新碟上架、推荐歌手
- 精选页：分类歌单无限滚动
- 播放：标准 ~ Hi-Res 音质、随机 / 循环、播放队列、灰色歌曲识别与第三方音源解锁
- 沉浸播放页：封面取色渐变背景、大字同步歌词
- 音乐库：喜欢的音乐、歌单、专辑、歌手、最近播放、音乐云盘
- 搜索：综合 / 单曲 / 歌手 / 专辑 / 歌单
- 系统集成：媒体键、控制中心 Now Playing、听歌打卡
- 内置 Sparkle 自动更新
