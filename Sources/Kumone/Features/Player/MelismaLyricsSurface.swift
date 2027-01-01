#if os(iOS)
import SwiftUI
import UIKit
import Combine
import CoreGraphics
import MelismaBackground
import MelismaKit
import MelismaStage

/// 沉浸页歌词：把 kumone 已经解析好的歌词直接喂给 MelismaKit 的原生渲染器。
///
/// 直接映射 —— kumone 的 `LyricLine` / `LyricWord` 里本来就带逐字
/// 时间（只有平台给了 `yrc` 才有；普通 `lrc` 只有行时间，走整行高亮），
/// 直接映射成 `MelismaKit.LyricsDocument` 即可，省掉一次解析。
///
/// 上游 v1.2.0 起歌词组件是 Metal 重写版，配置改为 8 组结构、事件改为
/// 富事件。这里只保留 Kumone 自己的用户设置（字号、字重、焦点位置、
/// 左右内边距、翻译/读音开关），其余外观与动效一律用上游默认值。
@MainActor
final class MelismaLyricsModel: ObservableObject {
    let lyricsView: LyricsView
    /// MelismaStage 单画布路径时，歌词表面归 stage 持有（背景 + 歌词同一张
    /// Metal 画布，plusLighter 才能读到实时背景像素）；普通路径为 nil。
    let stageView: MelismaStageView?

    private var cancellables = Set<AnyCancellable>()
    /// 外观设置单独一组：`unbind`（离开页面）不该把外观订阅一起扔掉。
    private var appearanceCancellables = Set<AnyCancellable>()
    private let compact: Bool
    /// 横屏布局。横屏不跟随设置里的「歌词位置」，固定回 0.44。
    private let horizontal: Bool
    private var baseConfiguration = LyricsConfiguration()
    private var installedLyrics: ParsedLyrics?
    private var installedTTML: TTMLPresentation?
    /// 当前文档时间相对播放时间的偏移。只有 TTML 与基准整体差一个前奏时
    /// 才非 0；平台逐字歌词永远是 0。
    private var installedTTMLShift: TimeInterval = 0
    /// 最近一次 reload 的输入，自愈重装时原样重放。
    private var lastReloadInputs: (lyrics: ParsedLyrics?, ttml: TTMLPresentation?, duration: TimeInterval)?
    private var installedDuration: TimeInterval = -1
    private var installedVerbatim = true
    private var installedTranslation = true
    /// 行级歌词走渲染器的「只有行时间」通道。
    private var lineTimingOnly = false
    /// 上一次装载的是哪首歌。切歌时 currentTrack 与 lyrics 会各自发布一次，
    /// 两次都走 reload 会让同一份文档装两遍，旧图层叠在新图层下面就是鬼影。
    private var installedTrackKey: String?
    /// 用户刚点了某一句：下一次时钟跳变要走 `.cascade`（双向级联），
    /// 而不是上游默认的 `.immediate` 硬切。
    private var cascadeSeekPending = false
    private var cascadeSeekDeadline = ContinuousClock.now

    /// 心跳。渲染器的时钟是「收到 playing:true 就自己按宿主时间外推」，
    /// 只在状态变化时喂采样还不够——AVPlayer 卡在缓冲、或者地址根本放不出来
    /// 的时候，没有任何事件会再触发一次同步，歌词就自顾自逐字往下跑。
    /// 每 0.2 秒自己推一次。
    private var heartbeat: Timer?
    private var lastPushedTime: TimeInterval = -1
    private var lastAdvanceAt = ContinuousClock.now

    /// 手动拖动歌词的每帧位移（正值向下），用于收起/唤出控制栏。
    var onUserScroll: ((CGFloat) -> Void)?
    /// 手动拖动歌词松手（`.ended`）。Stage 路径据此延后改歌词区域大小，
    /// 避免在拖动/惯性滚动中途改 `lyricsFrame` 打断滚动。
    var onUserScrollEnded: (() -> Void)?
    /// Stage 路径下歌词区域底部让开控制栏的高度（pt）。
    private var stageBottomInset: CGFloat = 0
    /// 点了歌词里的某一句（会顺带跳转），用于唤出控制栏。
    var onLyricTap: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?

    init(compact: Bool = false, horizontal: Bool = false, usesStage: Bool = false) {
        if usesStage {
            let stage = MelismaStageView(frame: .zero)
            self.stageView = stage
            self.lyricsView = stage.lyricsView
        } else {
            self.stageView = nil
            self.lyricsView = LyricsView(frame: .zero)
        }
        self.compact = compact
        self.horizontal = horizontal
        var config = LyricsConfiguration()
        // 封面下的小窗（compact）是沉浸页的「一瞥」，高度固定 160pt，
        // 字号跟着设置放大就只塞得下两行，所以它固定 17pt。
        // 横屏可视高度只有三百多点，正文按竖屏 27pt 一行就顶满，收到 22。
        config.typography.fontSize = compact ? 17 : (horizontal ? 22 : 27)
        config.typography.fontWeight = Self.legacyFontWeight(compact ? 0.72 : 0.6)
        // 两边都走系统字体（SF Pro + 系统 CJK fallback）的九档字重，
        // 不再让 CJK 单独指定 PingFang SC，否则同一字重会落到不同的字面。
        config.typography.cjkFontFamily = nil
        // 旧版翻译字重是 0.2 → CSS 500（medium），新版默认 regular(400)。
        config.typography.secondaryFontWeight = Self.legacyFontWeight(0.2)
        config.layout.focusPosition = compact ? 0.5 : (horizontal ? 0.44 : 0.40)
        // 旧版用 alignAnchor = .center（行高一半处对齐焦点位置），新版默认
        // 是 .top（行顶对齐），两者在同一 focusPosition 下视觉高度差半行。
        // 这里改成 center 与旧版对齐，字重同理走旧版的量化规则。
        config.layout.focusAnchor = .center
        config.layout.focusOffset = 0
        // 播放页永远压在深色封面/流体背景上，明确用深色墨水。
        config.appearance.palette = .dark
        if usesStage {
            // Stage 路径下歌词默认全不透明，隐藏歌词时改 contentOpacity。
            config.appearance.contentOpacity = 1.0
        }
        // 对齐旧版 0.4.0 的观感与帧预算（新版默认值更重，实机会掉帧）：
        // 模糊半径 1.0 / 上限 2.0、模糊不做渐变（每行只烘一次）、
        // 换句补扫窗口压到 0.02–0.06 秒、缓存预算 16MB、预渲染 300pt。
        config.effects.isBlurEnabled = true
        config.effects.blurRadius = 1.0
        config.effects.maxBlurRadius = 2.0
        config.effects.blurTransition = 0
        config.effects.blurRowStep = 1.25
        config.effects.bakesSettledBlur = true
        config.effects.isInactiveRowScaleEnabled = true
        config.effects.inactiveRowScale = 0.97
        config.motion.catchUpMinimum = 0.02
        config.motion.catchUpMaximum = 0.06
        config.motion.clickStagger = 0.055
        config.motion.dynamicSpringDuration = false
        config.motion.springDuration = 0.5
        config.motion.springBounce = 0.6
        config.behavior.timing.highlightAnticipation = 0.12
        config.behavior.timing.preservesCompletedParallelHighlight = false
        config.performance.fpsCap = 0
        config.performance.cacheBudgetBytes = 16 * 1024 * 1024
        config.performance.overscan = 300
        // 间奏三个点：保持旧版的大小与「不占焦点」行为。
        config.layout.interludeDotScale = 1.9
        config.motion.focusesInterludeSlot = false
        config.motion.compactsInterludeSlot = false
        baseConfiguration = config
        lyricsView.configuration = config
        // 普通路径：混合模式由宿主 SwiftUI 层施加（Kumone 的 plusLighter /
        // normal 逻辑），渲染器内部不叠；MelismaStage 路径相反——由 stage
        // 在片元着色器里用 plusLighter 直接读背景像素混色。
        lyricsView.defersSurfaceBlendToHost = !usesStage
        lyricsView.automaticDisplayUpdates = true
        lyricsView.onLineTap = { [weak self] event in
            guard let self, event.seekTime.isFinite else { return }
            // 点击是「跳句」：紧跟其后的时钟跳变交给 `.cascade`（双向级联），
            // 只对点击生效；拖进度条仍走上游默认判定。
            self.onLyricTap?()
            self.cascadeSeekPending = true
            self.cascadeSeekDeadline = ContinuousClock.now + .seconds(2)
            // 渲染器返回的是文档时间，TTML 平移过时要扣回偏移，
            // 播放器拿到的才是真实媒体时间。
            self.onSeek?(event.seekTime - self.installedTTMLShift)
        }
        lyricsView.onUserScroll = { [weak self] event in
            guard let self else { return }
            if event.phase == .ended {
                self.onUserScrollEnded?()
                return
            }
            guard event.phase == .changed else { return }
            // 上游事件 delta 为正 = 朝后面的歌词滚动（手指上滑）；
            // Kumone 旧回调以「手指下滑为正」，这里取反保持语义。
            self.onUserScroll?(-CGFloat(event.delta))
        }
        // 关掉长按歌词弹「复制 / 关闭翻译」菜单：给一个空的 onLongPress，
        // 上游会因此禁用内置 context menu；同时显式关掉行显示开关。
        lyricsView.onLongPress = { _ in }
        lyricsView.showsRowVisibilityMenuItems = false
        observeAppearance()
    }

    /// 字号 / 字重来自设置页（播放页功能），改了立刻生效。
    private func observeAppearance() {
        guard !compact else { return }
        applyAppearance()
        SettingsManager.shared.objectWillChange
            .sink { [weak self] _ in
                // objectWillChange 在 willSet 里发，值还没写进去，
                // 挪到下一个 runloop 再读。
                DispatchQueue.main.async { self?.applyAppearance() }
            }
            .store(in: &appearanceCancellables)
    }

    private func applyAppearance() {
        guard !compact else { return }
        lyricsView.configuration = configuration(lineTimingOnly: lineTimingOnly)
        // 滑杆拖动只改配置；再排一次布局保证几何立刻生效。
        lyricsView.setNeedsLayout()
        lyricsView.layoutIfNeeded()
    }

    /// 把 Kumone 设置里的 0…1 字重换算成旧版 0.4.0 的规则：
    /// `css = 400 + 500 * 值`，再四舍五入到最接近的 100 档。
    ///
    /// 旧版走的是 `UIFont.systemFont(weight:)` 的九档静态字重；新版走的是
    /// 可变字体 `wght` 轴（任意值都生效）。同一个 0.8 在旧版是 800（heavy），
    /// 在新版却是 800 的连续值，笔画看起来会偏粗。统一按旧版的量化规则取
    /// 最近的九档，两边才是同一个字面。
    static func legacyFontWeight(_ value: Double) -> LyricsFontWeight {
        let css = max(100, min(900, 400 + value * 500))
        let step = ((css - 100) / 100).rounded() * 100 + 100
        let clamped = max(100, min(900, step))
        let faces: [LyricsFontWeight] = [
            .ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black,
        ]
        let index = Int((clamped - 100) / 100)
        return faces[max(0, min(faces.count - 1, index))]
    }

    /// 当前字号 / 字重 + 指定的高亮模式。外观设置和歌词本体都会重建
    /// 配置，两边必须走同一个入口，否则后写的一方会把高亮模式冲掉。
    private func configuration(lineTimingOnly: Bool) -> LyricsConfiguration {
        var config = baseConfiguration
        if !compact {
            let settings = SettingsManager.shared
            config.typography.fontSize = settings.lyricsFontSize
            // 设置页 0…1 映射到 CSS 400…900，并按旧版规则量化到九档字重。
            config.typography.fontWeight = Self.legacyFontWeight(settings.lyricsFontWeight)
            // 上游 1.2 统一为单侧 horizontalPadding：普通歌词与对唱两列共用。
            // Stage 路径的 lyricsFrame 铺满全屏（不再是 32pt 内缩的内容区），
            // 把沉浸页原来左右各 32pt 的边距折算进内边距，既保持原来
            // 32 + 左右内边距的视觉边距，又避免行首字形被 GPU 裁掉。
            config.layout.horizontalPadding = SettingsManager.lyricsHorizontalInset + (stageView != nil ? 32 : 0)
            let focus = horizontal ? 0.44 : SettingsManager.lyricsFocusPosition
            config.layout.focusPosition = focus
            if stageView != nil {
                // Stage 路径没法再叠 SwiftUI mask：底部让开控制栏的高度用
                // focusOffset 抵消，让焦点行停在原来的屏幕位置；底部羽化
                // 比例按让开后的高度换算，等效旧版 mask 在进度条上方淡出。
                config.layout.focusOffset = -Double(stageBottomInset) * focus
                config.effects.bottomEdgeFadeFraction = stageBottomInset > 0.5 ? 0.16 : 0.03
            }
            config.content.showsTranslation = settings.showLyricsTranslation
            // 这一页以前固定开着罗马音 / 注音，设置页的「日文歌词读音」
            // 在沉浸页不生效。TTML 会把 <transliteration> 和 ruby 一起带进来，
            // 再不按设置走，用户选了「关闭」也会凭空多一行。
            config.content.showsRomanization = settings.lyricsAnnotation == .romaji
            config.content.showsRuby = settings.lyricsAnnotation == .furigana
        }
        config.effects.forcesLineTiming = lineTimingOnly
        return config
    }

    /// 订阅播放器时钟。MelismaKit 自己会在两次采样之间做有界插值，
    /// 所以这里只是「喂采样」，动画仍由它内部的 display link 驱动。
    ///
    /// 时间取 `livePlaybackTime`（直接读 AVPlayer 的当前时间）而不是
    /// `clock.progress`：后者是 0.2 秒一次的粗采样，拿它当锚点会把歌词
    /// 整体压在声音后面，越听越不对。
    func bind(player: PlayerService) {
        // 幂等重装。先拆再装，任何顺序都以最后一次为准。
        unbind()
        player.clock.$progress
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        // 暂停/继续必须立刻告诉渲染器。
        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        // 缓冲同样要同步：AVPlayer 卡在 waiting 时 isPlaying 还是 true，
        // 但音频一个字节都没出来，只按 isPlaying 喂时钟会让歌词自己往前走。
        player.$isBuffering
            .removeDuplicates()
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        // 心跳：兜住「没有任何事件、但音频其实没在走」的情况。
        heartbeat?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self, weak player] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                guard let player else { return }
                self.push(player)
            }
        }
        // .common：滚动歌词时主 runloop 会切到 tracking mode，
        // 默认 mode 的 timer 在那段时间里不触发。
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
    }

    /// 只喂采样，不做插值。
    private func push(_ player: PlayerService) {
        // 自愈：词已发布、归属也对，但渲染器里没有文档——说明任何一条
        // 装载路径都没走到。0.2 秒一拍的心跳里原样重放最近一次输入。
        if player.lyrics?.isEmpty == false,
           player.lyricsTrackID == player.currentTrack?.id,
           lyricsView.document?.groups.isEmpty != false,
           let last = lastReloadInputs {
            installedLyrics = nil
            installedTTML = nil
            installedTrackKey = nil
            reload(last.lyrics, ttml: last.ttml, duration: last.duration, force: true)
            return
        }
        let now = ContinuousClock.now
        // TTML 与基准版本整体差一个前奏时，文档时间 = 播放时间 + 偏移。
        let time = player.livePlaybackTime + installedTTMLShift
        // 这一拍相对上一拍跳了多少。正常播放每 0.2 秒只走 0.2 秒，
        // 超过 0.5 秒就是拖动进度条松手、外设跳转或点歌词句。
        let timeJump = abs(time - lastPushedTime)
        if timeJump > 0.01 {
            lastPushedTime = time
            lastAdvanceAt = now
        }
        // 播放状态用「播放意图」而不是「有没有出声」：seek / 混音交接时
        // isAudiblyPlaying 会因为 loading、isBuffering 短暂翻成 false。
        // 真的停住由 stalled 兜底（位置 0.5 秒没前进）。
        let stalled = player.isPlaying && (now - lastAdvanceAt) > .milliseconds(500)
        let playing = player.isPlaying && !stalled
        if cascadeSeekPending, now > cascadeSeekDeadline {
            cascadeSeekPending = false
        }
        // 用户点歌词句后的跳变走 `.cascade`（双向级联），门槛放低到 0.2 秒；
        // 其余跳变（进度条拖动、外设）由上游按时间差自动判定，用默认动效。
        let rendered = lyricsView.lastFrame?.timeline.time ?? lastPushedTime
        if lyricsView.isFollowing, cascadeSeekPending,
           abs(time - rendered) > 0.2 {
            cascadeSeekPending = false
            _ = lyricsView.synchronize(
                time: time, playing: playing, seek: true, motion: .cascade)
        } else if timeJump > 0.5 {
            // 拖动进度条松手：新版只按 0.5 秒阈值判定「不连续」，但用户
            // 可能还在手动浏览态（isFollowing == false），或这次跳变恰好
            // 落在级联窗口里，上游不会恢复跟随，歌词就停在原地。这里显式
            // 交还跟随并走一次带 seek 的同步，保证松手后立刻滚到新位置。
            _ = lyricsView.synchronize(
                time: time, playing: playing, seek: true, motion: .cascade)
            if !lyricsView.isFollowing {
                lyricsView.followCurrentLyrics()
            }
        }
        _ = lyricsView.synchronize(time: time, playing: playing)
    }

    func unbind() {
        cancellables.removeAll()
        heartbeat?.invalidate()
        heartbeat = nil
    }

    /// 面板重新变得可见时补一次排版和绘制。
    func forceRedraw() {
        guard lyricsView.document?.groups.isEmpty == false else { return }
        lyricsView.setNeedsLayout()
        lyricsView.layoutIfNeeded()
        _ = lyricsView.render(at: CACurrentMediaTime())
    }

    /// 控制栏收起/展开。焦点位置由上游按视口比例处理，这里只记录状态。
    func setChromeHidden(_ hidden: Bool) {
        _ = hidden
    }

    /// Stage 路径：歌词区域底部让开控制栏的高度（pt）。
    ///
    /// 控制栏可见时歌词区域缩短到进度条上方，歌词自带的底部羽化（16%）
    /// 就在进度条上方淡出，对应旧版 SwiftUI mask 的 0.84/1.0 渐隐；
    /// 收起后恢复整高，只在最底边保留很窄的羽化。焦点行用 focusOffset
    /// 补偿，切换时不会上下跳。
    func setStageBottomInset(_ inset: CGFloat) {
        guard stageView != nil else { return }
        let clamped = max(0, inset)
        guard abs(clamped - stageBottomInset) > 0.5 else { return }
        stageBottomInset = clamped
        lyricsView.configuration = configuration(lineTimingOnly: lineTimingOnly)
        lyricsView.setNeedsLayout()
    }

    /// Stage 路径下歌词和背景同属一个渲染循环（停掉显示会连背景一起停），
    /// 隐藏歌词只能改 contentOpacity。
    func setLyricsVisible(_ visible: Bool) {
        let opacity = visible ? 1.0 : 0.0
        guard baseConfiguration.appearance.contentOpacity != opacity else { return }
        baseConfiguration.appearance.contentOpacity = opacity
        lyricsView.configuration = configuration(lineTimingOnly: lineTimingOnly)
        lyricsView.setNeedsLayout()
    }

    func hardReset() {
        installedLyrics = nil
        installedTTML = nil
        installedTTMLShift = 0
        cascadeSeekPending = false
        installedTrackKey = nil
        installedDuration = -1
        lastPushedTime = -1
        lastAdvanceAt = .now
        lyricsView.clear(time: 0, playing: false)
        lyricsView.setNeedsLayout()
        lyricsView.layoutIfNeeded()
    }

    /// 歌词、时长或显示选项变化时才重建文档；其余时候只让时钟推进。
    func reload(
        _ lyrics: ParsedLyrics?,
        ttml: TTMLPresentation? = nil,
        duration: TimeInterval,
        force: Bool = false
    ) {
        lastReloadInputs = (lyrics, ttml, duration)
        // 所有权校验：只有播放器认定「这份歌词属于当前这首歌」才允许装载。
        let currentID = PlayerService.shared.currentTrack?.id
        let owned = PlayerService.shared.lyricsTrackID == currentID
        guard owned else {
            installedLyrics = nil
            installedTTML = nil
            installedTTMLShift = 0
            installedTrackKey = currentID.map(String.init)
            installedDuration = duration
            installedVerbatim = SettingsManager.shared.verbatimLyrics
            installedTranslation = SettingsManager.shared.showLyricsTranslation
            lyricsView.clear(time: 0, playing: false)
            lyricsView.setNeedsLayout()
            lyricsView.layoutIfNeeded()
            return
        }

        let verbatim = SettingsManager.shared.verbatimLyrics
        let translation = SettingsManager.shared.showLyricsTranslation
        let trackKey = PlayerService.shared.currentTrack.map { "\($0.id)" } ?? ""
        let trackChanged = trackKey != installedTrackKey
        let documentChanged = trackChanged || lyrics != installedLyrics || ttml != installedTTML

        guard force
            || documentChanged
            || abs(duration - installedDuration) > 0.5
            || verbatim != installedVerbatim
            || translation != installedTranslation
        else {
            return
        }

        let wasEmpty = installedLyrics == nil
        installedLyrics = lyrics
        installedTTML = ttml
        installedTTMLShift = ttml?.shift ?? 0
        installedDuration = duration
        installedVerbatim = verbatim
        installedTranslation = translation
        installedTrackKey = trackKey

        let fresh = trackChanged || wasEmpty
        let ttmlShift = ttml?.shift ?? 0
        let base: TimeInterval = fresh
            ? PlayerService.shared.progress
            : PlayerService.shared.livePlaybackTime
        let time = base + ttmlShift
        let playing = fresh ? false : PlayerService.shared.isAudiblyPlaying

        guard ttml != nil || (lyrics?.isEmpty == false) else {
            lyricsView.clear(time: time, playing: playing)
            lyricsView.setNeedsLayout()
            lyricsView.layoutIfNeeded()
            return
        }

        let wantsLineTiming = ttml.map { !$0.document.isWordTimed }
            ?? !(lyrics?.hasWordTiming ?? false)
        if wantsLineTiming != lineTimingOnly {
            lineTimingOnly = wantsLineTiming
            lyricsView.configuration = configuration(lineTimingOnly: wantsLineTiming)
        }

        if documentChanged && installedLyrics != nil {
            lyricsView.clear(time: time, playing: playing)
        }

        let document: MelismaKit.LyricsDocument
        if let ttml {
            document = ttml.document
        } else if let lyrics {
            document = Self.document(
                from: lyrics,
                duration: duration,
                verbatim: verbatim,
                translation: translation
            )
        } else {
            lyricsView.clear(time: time, playing: playing)
            lyricsView.setNeedsLayout()
            lyricsView.layoutIfNeeded()
            return
        }

        lyricsView.install(
            document: document,
            mediaDuration: duration,
            time: time,
            playing: playing
        )
        if documentChanged {
            lyricsView.setNeedsLayout()
            lyricsView.layoutIfNeeded()
        }
    }

    private static func document(
        from parsed: ParsedLyrics,
        duration: TimeInterval,
        verbatim: Bool,
        translation: Bool
    ) -> MelismaKit.LyricsDocument {
        var groups: [MelismaKit.LyricGroup] = []
        groups.reserveCapacity(parsed.lines.count)
        // 这份歌词里有没有真正的逐字行。只有混着逐字的文档才需要给
        // 补齐行造逐字时间：纯行级歌词全部走整行分支，颜色本来就一致。
        let hasAnyWordTiming = parsed.lines.contains { ($0.words?.count ?? 0) > 1 }

        for (index, line) in parsed.lines.enumerated() {
            let start = line.time
            // 行的结束时间必须盖住它最后一个字。
            let lastWordEnd = line.words?.last?.end ?? start
            let end = max(line.end, lastWordEnd, start + 0.25)
            let range = MelismaKit.LyricRange(start, end)

            var words: [MelismaKit.LyricWord] = []
            if verbatim, let timed = line.words, timed.count > 1 {
                words.reserveCapacity(timed.count)
                for (wordIndex, word) in timed.enumerated() {
                    words.append(
                        MelismaKit.LyricWord(
                            sourceID: "\(index)-\(wordIndex)",
                            text: word.text,
                            range: MelismaKit.LyricRange(
                                word.start,
                                max(word.end, word.start + 0.04)
                            )
                        )
                    )
                }
            } else if verbatim, hasAnyWordTiming, end > start,
                      Array(line.text).count > 1 {
                // 逐字歌里补进来的整行：按字符均分时间，走和逐字行完全
                // 同一条渲染路径。
                let characters = Array(line.text)
                let step = (end - start) / Double(characters.count)
                words = characters.enumerated().map { offset, character in
                    MelismaKit.LyricWord(
                        sourceID: "\(index)-\(offset)",
                        text: String(character),
                        range: MelismaKit.LyricRange(
                            start + step * Double(offset),
                            start + step * Double(offset + 1)
                        )
                    )
                }
            } else {
                // 只有行级时间：整行当作一个词，但时间必须铺满整行。
                words = [
                    MelismaKit.LyricWord(
                        sourceID: "\(index)",
                        text: line.text,
                        range: MelismaKit.LyricRange(start, end))
                ]
            }

            var translations: [MelismaKit.LyricTextLayer] = []
            if translation, let text = line.translation, !text.isEmpty {
                translations.append(
                    MelismaKit.LyricTextLayer(language: "zh-Hans", text: text)
                )
            }

            var romanizations: [MelismaKit.LyricTextLayer] = []
            if let romaji = line.romaji, !romaji.isEmpty {
                romanizations.append(
                    MelismaKit.LyricTextLayer(language: "romaji", text: romaji)
                )
            }

            let main = MelismaKit.LyricLine(
                sourceID: "line-\(index)",
                range: range,
                words: words,
                translations: translations,
                romanizations: romanizations,
                isWordTimed: words.count > 1
            )
            groups.append(MelismaKit.LyricGroup(main: main))
        }

        // 一律按 .word 交给渲染器，哪怕这一行只有一个 50 ms 的词。
        return MelismaKit.LyricsDocument(
            groups: groups,
            title: "",
            mediaDuration: duration,
            declaredTimingMode: .word,
            diagnostics: []
        )
    }
}

/// 把 `LyricsView` 挂进 SwiftUI。
///
/// 上游 1.2 移除了 `MelismaKitSwiftUI` 的 `MelismaKitViewRepresentable`，
/// 这里保留一个最小的本地桥接，仍然以 `LyricsView` 为唯一事实源。
@MainActor
private struct MelismaLyricsViewRepresentable: UIViewRepresentable {
    let view: LyricsView
    let onUpdate: (LyricsView) -> Void

    func makeUIView(context: Context) -> LyricsView {
        view
    }

    func updateUIView(_ uiView: LyricsView, context: Context) {
        onUpdate(uiView)
    }
}

struct MelismaLyricsSurface: View {
    @ObservedObject var model: MelismaLyricsModel
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var settings = SettingsManager.shared
    /// 上下边缘渐隐。渲染器是硬裁的，滚动时行会贴着边界被切掉半截。
    var edgeFade: Bool = true
    /// 控制栏是否已收起。
    var chromeHidden: Bool = false
    /// 底部完全不透明的位置（0…1）。
    var bottomOpaque: CGFloat = 0.86
    /// 底部完全透明的位置（0…1）。
    var bottomFadeEnd: CGFloat = 0.97
    /// 手动拖动歌词：正值向下、负值向上。
    var onUserScroll: ((CGFloat) -> Void)? = nil
    /// 点歌词行（跳转）时回调。
    var onLyricTap: (() -> Void)? = nil
    /// 这一块歌词是否在前台可见。不可见时停掉帧循环。
    var active: Bool = true

    var body: some View {
        MelismaLyricsViewRepresentable(view: model.lyricsView) { [model] _ in
            // SwiftUI 刷新必达：player 的歌/词/TTML 任一变化都会让本视图
            // 重算并走到这里。装载不再依赖订阅链的时序。
            model.reload(player.lyrics, ttml: player.lyricTTML, duration: player.duration)
        }
            .background(Color.clear)
            .mask {
                if edgeFade {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.08),
                            .init(color: .black,
                                  location: min(max(bottomOpaque, 0.5), 0.94)),
                            .init(color: .clear,
                                  location: min(max(bottomFadeEnd, bottomOpaque + 0.02), 0.995)),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    Color.black
                }
            }
            .onAppear {
                model.onSeek = { player.seek(to: $0) }
                model.onUserScroll = onUserScroll
                model.onLyricTap = onLyricTap
                model.setChromeHidden(chromeHidden)
                model.lyricsView.automaticDisplayUpdates = active
                model.bind(player: player)
                model.reload(
                    player.lyrics, ttml: player.lyricTTML, duration: player.duration)
            }
            .onReceive(player.$currentTrack) { _ in
                model.hardReset()
                model.reload(
                    player.lyrics, ttml: player.lyricTTML,
                    duration: player.duration, force: true)
            }
            .onReceive(player.$lyrics) { lyrics in
                model.reload(lyrics, ttml: nil, duration: player.duration)
            }
            .onChange(of: chromeHidden) { hidden in
                model.setChromeHidden(hidden)
            }
            .onChange(of: active) { value in
                model.lyricsView.automaticDisplayUpdates = value
                if value { model.forceRedraw() }
            }
            .onChange(of: hasLyrics) { shown in
                if shown { model.forceRedraw() }
            }
            .onReceive(player.$lyricTTML) { ttml in
                model.reload(player.lyrics, ttml: ttml, duration: player.duration)
            }
    }

    /// 播放器手上有没有这首歌的词（行级或 TTML 任一份）。
    private var hasLyrics: Bool {
        player.lyrics?.isEmpty == false || player.lyricTTML != nil
    }

}

/// 封面下方那块歌词窗：和全屏歌词共用同一个渲染器，只是矮一些。
struct CompactMelismaLyrics: View {
    @EnvironmentObject private var player: PlayerService
    @StateObject private var model: MelismaLyricsModel
    var onOpen: () -> Void

    init(onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        _model = StateObject(wrappedValue: MainActor.assumeIsolated {
            MelismaLyricsModel(compact: true)
        })
    }

    var body: some View {
        ZStack {
            // 交互全部让给下面的透明层：这里只负责显示，点行跳转留给全屏页。
            MelismaLyricsSurface(model: model, edgeFade: true)
                .allowsHitTesting(false)

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
        }
        .frame(height: 160)
    }
}

// MARK: - MelismaStage（流体背景 + 歌词单画布）

/// 把 `MelismaStageView` 挂进 SwiftUI：流体背景与歌词同一张 CAMetalLayer，
/// 歌词的 `.plusLighter` 在片元着色器里直接与实时背景像素混合（真机混色）。
@MainActor
private struct MelismaStageViewRepresentable: UIViewRepresentable {
    let view: MelismaStageView
    let artwork: CGImage?
    let isPlaying: Bool
    let lyricsFrame: CGRect?
    let audioEnergyProvider: @MainActor () -> BackdropAudioEnergy

    func makeUIView(context: Context) -> MelismaStageView {
        if view.audioEnergyProvider == nil {
            view.audioEnergyProvider = audioEnergyProvider
        }
        if view.isPlaying != isPlaying { view.isPlaying = isPlaying }
        view.artwork = artwork
        var config = view.stageConfiguration
        // 还没量到歌词区域时给一个零矩形：避免歌词先铺满全屏再跳一下。
        config.lyricsFrame = lyricsFrame ?? .zero
        view.stageConfiguration = config
        return view
    }

    func updateUIView(_ uiView: MelismaStageView, context: Context) {
        if uiView.audioEnergyProvider == nil {
            uiView.audioEnergyProvider = audioEnergyProvider
        }
        if uiView.isPlaying != isPlaying { uiView.isPlaying = isPlaying }
        if uiView.artwork !== artwork { uiView.artwork = artwork }
        let frame = lyricsFrame ?? .zero
        if uiView.stageConfiguration.lyricsFrame != frame {
            var config = uiView.stageConfiguration
            config.lyricsFrame = frame
            uiView.stageConfiguration = config
        }
    }
}

/// 流体背景 + 沉浸竖屏：背景与歌词走 MelismaStage 同一画布。
struct MelismaLyricsStageSurface: View {
    @ObservedObject var model: MelismaLyricsModel
    @EnvironmentObject private var player: PlayerService
    let artwork: CGImage?
    let lyricsFrame: CGRect?
    /// 歌词区域底部让开控制栏的高度（pt），0 表示铺满。
    let bottomInset: CGFloat
    let active: Bool
    let onUserScroll: ((CGFloat) -> Void)?
    let onUserScrollEnded: (() -> Void)?

    var body: some View {
        if let stage = model.stageView {
            MelismaStageViewRepresentable(
                view: stage,
                artwork: artwork,
                isPlaying: player.isPlaying,
                lyricsFrame: lyricsFrame,
                audioEnergyProvider: {
                    let spectrum = AudioSpectrum.shared
                    return BackdropAudioEnergy(
                        bass: spectrum.level(at: 0),
                        lowMid: spectrum.level(at: 1),
                        midHigh: spectrum.level(at: 2),
                        presence: spectrum.level(at: 3)
                    )
                }
            )
            .ignoresSafeArea()
            .onAppear {
                model.onSeek = { player.seek(to: $0) }
                model.onUserScroll = onUserScroll
                model.onUserScrollEnded = onUserScrollEnded
                model.onLyricTap = nil
                model.setLyricsVisible(active)
                model.setStageBottomInset(bottomInset)
                model.bind(player: player)
                model.reload(player.lyrics, ttml: player.lyricTTML, duration: player.duration)
            }
            .onChange(of: bottomInset) { inset in
                model.setStageBottomInset(inset)
            }
            .onReceive(player.$currentTrack) { _ in
                model.hardReset()
                model.reload(
                    player.lyrics, ttml: player.lyricTTML,
                    duration: player.duration, force: true)
            }
            .onReceive(player.$lyrics) { lyrics in
                model.reload(lyrics, ttml: nil, duration: player.duration)
            }
            .onReceive(player.$lyricTTML) { ttml in
                model.reload(player.lyrics, ttml: ttml, duration: player.duration)
            }
            .onChange(of: active) { value in
                model.setLyricsVisible(value)
                if value { model.forceRedraw() }
            }
            .onChange(of: hasLyrics) { shown in
                if shown { model.forceRedraw() }
            }
        }
    }

    private var hasLyrics: Bool {
        player.lyrics?.isEmpty == false || player.lyricTTML != nil
    }
}

/// 播放页 backdrop 槽里用的 stage 宿主：自己持有一个 stage 版歌词模型。
struct MelismaLyricsStageBackdrop: View {
    @StateObject private var model: MelismaLyricsModel
    let artwork: CGImage?
    let lyricsFrame: CGRect?
    let bottomInset: CGFloat
    let active: Bool
    let onUserScroll: ((CGFloat) -> Void)?
    let onUserScrollEnded: (() -> Void)?

    init(
        artwork: CGImage?,
        lyricsFrame: CGRect?,
        bottomInset: CGFloat,
        active: Bool,
        onUserScroll: ((CGFloat) -> Void)?,
        onUserScrollEnded: (() -> Void)?
    ) {
        self.artwork = artwork
        self.lyricsFrame = lyricsFrame
        self.bottomInset = bottomInset
        self.active = active
        self.onUserScroll = onUserScroll
        self.onUserScrollEnded = onUserScrollEnded
        _model = StateObject(wrappedValue: MainActor.assumeIsolated {
            MelismaLyricsModel(usesStage: true)
        })
    }

    var body: some View {
        MelismaLyricsStageSurface(
            model: model,
            artwork: artwork,
            lyricsFrame: lyricsFrame,
            bottomInset: bottomInset,
            active: active,
            onUserScroll: onUserScroll,
            onUserScrollEnded: onUserScrollEnded
        )
    }
}
#endif
