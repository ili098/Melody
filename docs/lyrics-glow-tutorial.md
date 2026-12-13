# 歌词「融合背景 + 发光高亮」实现教程

> 效果：歌词看起来像从背景里长出来的 —— 背景是什么颜色，歌词就带什么颜色；
> 当前行的逐字扫光又足够亮，像在发光。
>
> 关键点：**歌词本身不取背景色**，只画白色，用 `plusLighter` 加法混合让背景透上来。

---

## 一、整体原理

```
封面 3×3 取色 ──► 压暗/提饱和 ──► MeshGradient 流动背景
                                      │
白色歌词 + alpha 0.26/0.56/1.0        │
当前行纯白 + glow                     ▼
        └──────── .blendMode(.plusLighter) ────────┘
                          屏幕
```

三件事叠加出效果：

1. **白色歌词**：文字只有白色和透明度，没有自己的颜色。
2. **加法混合**：`plusLighter` 把歌词的白色叠加到背景像素上，背景颜色自然透进歌词。
3. **亮度差**：非当前行 0.26、当前行 1.0 + 发光，逐字扫光才有对比。

---

## 二、第一步：背景取色

文件：`Sources/Kumone/DesignSystem/ArtworkPalette.swift`

把封面缩到 10×10，按 3×3 分区求平均，得到 9 个颜色：

```swift
var grid = [SIMD3<Double>](repeating: .zero, count: 9)
for y in 0..<size {
    for x in 0..<size {
        let index = min(2, y * 3 / size) * 3 + min(2, x * 3 / size)
        grid[index] += SIMD3(r, g, b)
    }
}
```

然后压暗、提饱和（`FlowPalette`），否则浅色封面会把整屏冲成灰白：

```swift
let value = min(max(targetValues[index] + valueOffset, 0.12), 0.54)
let saturation = min(max(roleSaturation, 0.12), 0.96)
```

产物：

```swift
struct ArtworkColors {
    var primary: Color
    var secondary: Color
    var flowing: [SIMD3<Double>]   // 9 个，喂 MeshGradient
    var luminous: SIMD3<Double>    // 光斑用的高亮色
}
```

> 取色失败时回退 `ArtworkColors.fallback`，不要留空数组。

---

## 三、第二步：流动背景

文件：`Sources/Kumone/Features/Player/NowPlayingFlowingLightBackground.swift`

```swift
MeshGradient(width: 3, height: 3, points: meshPoints, colors: meshColors)
```

- `meshColors` 用 `colors.flowing` 的 9 个颜色；
- 两团 `RadialGradient` 用 `.blendMode(.screen)` 叠上去；
- `TimelineView(.animation(paused: !isPlaying))` 驱动缓慢漂移，暂停时冻结。

背景只负责「有颜色、会动」，不参与歌词的颜色计算。

---

## 四、第三步：歌词配色

文件：`Sources/Kumone/Features/Player/MelismaLyricsSurface.swift` 的 `init`

```swift
config.palette.mainActive = .white
config.palette.mainInactive = LyricsColor(1, 1, 1, alpha: 0.26)
config.palette.lineTimingInactive = LyricsColor(1, 1, 1, alpha: 0.26)
config.palette.emphasisGlow = .white

config.palette.translation = LyricsColor(1, 1, 1, alpha: 0.26)
config.palette.lineTimingSubInactive = LyricsColor(1, 1, 1, alpha: 0.56)

config.palette.backgroundActive = LyricsColor(1, 1, 1, alpha: 0.86)
config.palette.backgroundInactive = LyricsColor(1, 1, 1, alpha: 0.55)
config.palette.backgroundKaraoke = LyricsColor(1, 1, 1, alpha: 0.90)

config.blendOpacity = 0.88
config.glow = true
config.glowRadiusScale = 1.2
config.highlightMode = .smooth
```

参数作用：

| 参数 | 作用 | 推荐 | 调大 | 调小 |
| --- | --- | --- | --- | --- |
| `mainInactive` | 非当前行亮度 | 0.26 | 整屏发灰、看不出焦点 | 背景暗时几乎看不见 |
| `lineTimingSubInactive` | 行级副行（翻译） | 0.56 | 翻译抢正文 | 翻译太暗 |
| `emphasisGlow` | 当前行辉光颜色 | 白 | —— | —— |
| `glowRadiusScale` | 辉光半径 | 1.2 | 光晕糊、耗 GPU | 没发光感 |
| `blendOpacity` | plusLighter 整体强度 | 0.88 | 过曝 | 不够融合 |
| `highlightMode` | `.smooth` 逐字扫光 | smooth | —— | `.discrete` 适合行级 |

> 行级歌词（没有逐字时间）用 `lineTimingOnly = true`，整行点亮，不要用离散高亮，
> 否则单 atom 的行会永远算出 progress=1，整行一直白着。

---

## 五、第四步：SwiftUI 层加法混合

文件：`Sources/Kumone/Features/Player/NowPlayingView.swift`

```swift
MelismaLyricsSurface(...)
    .opacity(hasLyrics ? 1 : 0)
    .allowsHitTesting(hasLyrics)
    // 关键：整层加法混合
    .blendMode(.plusLighter)
```

注意：

- `blendMode` 放在 `mask` 之后（最外层），否则会被 mask 分组隔离；
- 背景必须是**不透明**的（`drawingGroup(opaque: true)`），plusLighter 才有东西可叠；
- 不要给歌词层再加不透明背景色，会把背景挡掉。

---

## 六、第五步：逐字时间从哪里来

- 网易云 `yrc` / QQ `qrc` / 酷狗 `krc`：解析成每行 `words`；
- Apple Music TTML：`LyricsDocument` 里的 `LyricWord.range`；
- 普通 `lrc`：只有行时间，`lineTimingOnly = true`，整行点亮。

没有逐字时间时不要硬造逐字，行级高亮反而更稳。

---

## 七、常见问题

**1. 太亮/整屏白**
`plusLighter` 会把 0.26 抬高。先把 `mainInactive` 降到 0.22，再降 `blendOpacity` 到 0.8。

**2. 浅色封面看不清**
`ArtworkPalette` 里把 `targetValues` 压到 0.12–0.54，别让封面原亮度直接进背景。

**3. 当前行不发光**
检查 `glow = true`、`emphasisGlow = .white`；行级歌词还要确认 `lineTimingOnly = true`。

**4. 长歌词掉帧**
>60 行自动降级：`blurRadius 0.6 / max 1.2`、`overscan 200`、`renderScale 0.9`、缓存 28MB。
还不够就临时 `config.blur = false` 验证是不是模糊烘焙的锅。

**5. 切歌后高亮停住**
时钟没喂：心跳每 0.2 秒 `synchronize(time:playing:)`，并在文档为空时补装。

**6. 点击歌词后一抽一抽**
跳转后的 2 秒内沿用点击那一刻的 `playing` 状态，并且用 seek 目标进度而不是 AVPlayer 旧位置，
否则 loading 会把逐字翻成停—跑—停。

---

## 八、真机验证清单

- [ ] 深色封面：歌词是否带背景色，当前行是否明显更亮
- [ ] 浅色封面：非当前行是否还能看清
- [ ] 逐字歌：扫光是否连续，经过字时有没有突然整行白
- [ ] 行级歌：整行点亮/压暗是否干净，没有半行亮
- [ ] 暂停：高亮是否停住，不自己往前跑
- [ ] 切歌：新歌词是否一次出现，当前行在设定的焦点位置
- [ ] 长歌词滚动：弹簧是否顺，掉帧是否可接受

---

## 九、代码位置

| 内容 | 文件 |
| --- | --- |
| 歌词配色/发光/扫光 | `Sources/Kumone/Features/Player/MelismaLyricsSurface.swift` |
| plusLighter 叠加 | `Sources/Kumone/Features/Player/NowPlayingView.swift`（`IOSImmersiveLyricsColumn`） |
| 封面 3×3 取色 | `Sources/Kumone/DesignSystem/ArtworkPalette.swift` |
| 流动光影背景 | `Sources/Kumone/Features/Player/NowPlayingFlowingLightBackground.swift` |
| 逐字渲染器 | `Vendor/melismakit-ios/Sources/MelismaKit/LayerRenderer.swift` |
