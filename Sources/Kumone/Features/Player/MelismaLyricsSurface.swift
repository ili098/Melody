#if os(iOS)
import SwiftUI
import UIKit
import Combine
import MelismaKit
import MelismaKitSwiftUI

/// 沉浸页歌词：把 kumone 已经解析好的歌词直接喂给 MelismaKit 的原生渲染器。
///
/// 直接映射 —— kumone 的 `LyricLine` / `LyricWord` 里本来就带逐字
/// 时间（只有平台给了 `yrc` 才有；普通 `lrc` 只有行时间，走整行高亮），
/// 直接映射成 `MelismaKit.LyricsDocument` 即可，省掉一次解析。
@MainActor
final class MelismaLyricsModel: ObservableObject {
    let lyricsView = LyricsView(frame: .zero)

    private var cancellables = Set<AnyCancellable>()
    /// 外观设置单独一组：`unbind`（离开页面）不该把外观订阅一起扔掉。
    private var appearanceCancellables = Set<AnyCancellable>()
    private let compact: Bool
    private var baseConfiguration = LyricsConfiguration()
    private var installedLyrics: ParsedLyrics?
    private var installedTTML: TTMLPresentation?
    /// 当前文档时间相对播放时间的偏移。只有 TTML 与基准整体差一个前奏时
    /// 才非 0；平台逐字歌词永远是 0。
    private var installedTTMLShift: TimeInterval = 0
    /// 用户刚点了某一句：下一次时钟跳变要走 `.cascade` 的双向级联滚动，
    /// 而不是瞬间平移。只对点击生效，拖动进度条仍是 `.immediate`。
    private var cascadeSeekPending = false
    private var cascadeSeekDeadline = ContinuousClock.now
    /// 点歌词后的 seek 缓冲窗口。这段时间按「播放意图」算，别让渲染器
    /// 收到一帧暂停态：那会把刚起跳的 cascade 和逐字一起定住，恢复时
    /// 再冲一下，就是点完一抽一抽的观感（MeloX 同样保持 playing）。
    private var lyricTapSeekUntil = ContinuousClock.now
    /// 最近一次 reload 的输入，自愈重装时原样重放。
    private var lastReloadInputs: (lyrics: ParsedLyrics?, ttml: TTMLPresentation?, duration: TimeInterval)?
    private var installedDuration: TimeInterval = -1
    private var installedVerbatim = true
    private var installedTranslation = true
    /// 行级歌词走渲染器的「只有行时间」通道。
    ///
    /// 这条通道按整行算亮度：当前行一次点亮、其余行压暗，既没有逐字
    /// 扫光，也不会出现短句整行纯白。离散高亮不能用于行级歌词——它对
    /// 单 atom 的行永远算出 `progress = 1`，会把同一段里的短句全点亮。
    private var lineTimingOnly = false
    /// 上一次装载的是哪首歌。切歌时 currentTrack 与 lyrics 会各自发布一次，
    /// 两次都走 reload 会让同一份文档装两遍，旧图层叠在新图层下面就是鬼影。
    private var installedTrackKey: String?
    /// 长歌词降级档：行数一多，弹簧滚动每帧都要烘焙模糊位图，
    /// 主线程直接顶到帧预算。开着混音引擎时更明显。
    private var heavyDocument = false
    /// 混音引擎的显示时钟。双 deck 引擎的位置要走音频队列同步取，
    /// 心跳里每 0.2 秒读一次会卡主线程，队列忙时还会拿到上一拍的镜像值，
    /// 歌词就忽前忽后。这里改用引擎已经发布到主线程的 `progress` 外推。
    private var autoMixClock = AutoMixLyricsClock()
    private var autoMixClockAnchored = false

    /// 心跳。渲染器的时钟是「收到 playing:true 就自己按宿主时间外推」，
    /// 只在状态变化时喂采样还不够——AVPlayer 卡在缓冲、或者地址根本放不出来
    /// 的时候，没有任何事件会再触发一次同步，歌词就自顾自逐字往下跑。
    /// 每 0.2 秒自己推一次，顺便检查音频位置有没有真的在前进。
    private var heartbeat: Timer?
    private var lastPushedTime: TimeInterval = -1
    private var lastAdvanceAt = ContinuousClock.now

    /// MelismaKit 自带的 pan 只用来纵向浏览歌词，但它会把手势全部吃掉，
    /// 外层「左滑看评论」的 TabView 就再也收不到水平拖动。用一个 delegate
    /// 把水平方向的 pan 放回给分页器。
    private let panGate = VerticalPanGate()

    /// 手动拖动歌词的每帧位移（正值向下），用于收起/唤出控制栏。
    var onUserScroll: ((CGFloat) -> Void)?
    /// 点了歌词里的某一句（会顺带跳转），用于唤出控制栏。
    var onLyricTap: (() -> Void)?

    var onSeek: ((TimeInterval) -> Void)? {
        didSet {
            lyricsView.onSeek = { [weak self] time in
                guard let self else { return }
                // 点击是「跳句」，不是拖进度条：紧跟其后的时钟跳变交给
                // `.cascade`（MelismaKit 文档里点击行的指定动效），
                // 让新旧两段歌词按阅读方向级联跟进。
                self.onLyricTap?()
                self.cascadeSeekPending = true
                self.cascadeSeekDeadline = ContinuousClock.now + .seconds(2)
                self.lyricTapSeekUntil = ContinuousClock.now + .milliseconds(1500)
                // 渲染器给的是文档时间；TTML 平移过时，播放器要的是
                // 真实媒体时间，得把偏移扣回去，否则点哪跳哪都差一截。
                self.onSeek?(time - self.installedTTMLShift)
            }
        }
    }

    init(compact: Bool = false, horizontal: Bool = false) {
        self.compact = compact
        var config = LyricsConfiguration()
        // 与原来大封面下的三行歌词一致：当前行 17pt 粗体、其余 14pt。
        // MelismaKit 用统一字号 + 内部缩放，这里取 17，非焦点行由它自己缩。
        // 横屏可视高度只有三百多点，正文按竖屏 27pt 一行就顶满，收到 22。
        config.fontSize = compact ? 17 : (horizontal ? 22 : 27)
        config.fontWeight = compact ? 0.72 : 0.6
        // 焦点行压在偏上位置，给下方的翻译和封面留空间。
        config.alignPosition = compact ? 0.5 : (horizontal ? 0.44 : 0.40)
        config.springDuration = 0.5
        config.springBounce = 0.6
        config.showTranslation = true
        config.showRomanization = true
        config.showRuby = true
        // 三个点的间奏指示器默认只有正文的 1.15 倍，实机上太小、
        // 几乎看不出那里是「等一拍」。
        config.interludeDotScale = 1.9
        // 间奏点只在两行之间占一个槽位，不接管焦点，也不把滚动中心
        // 挪到三个点上。
        config.motion.focusInterludeSlot = false
        config.palette.mainActive = .white
        config.palette.mainInactive = LyricsColor(1, 1, 1, alpha: 0.45)
        config.palette.lineTimingInactive = LyricsColor(1, 1, 1, alpha: 0.45)
        // 不要把「刚唱完、还在前景缓冲段里」的行继续按全亮渲染：
        // 那会让夹在两句之间的短句（只有几个字）也整行发白，看起来像
        // 非当前行被选中。当前行之外一律走暗色。
        config.preserveCompletedHighlight = false
        // 翻译沿用正文的墨色（mainActive，纯白），不再是偏蓝的灰调；
        // 亮度由渲染器按所在行算并封顶 0.3——当前行还是原来的 0.3，
        // 未播放行跟着原文一起压暗，不会反过来比原文更亮。
        config.palette.translation = LyricsColor(1, 1, 1, alpha: 0.3)
        config.palette.lineTimingSubInactive = LyricsColor(1, 1, 1, alpha: 0.3)
        // 播放器喂进来的是真实媒体时间，渲染器不要再自己提前 0.6 秒
        //（`leadIn` 默认值）：那会让逐字和整行都跑在人声前面。
        // MeloX 在 iOS 上同样关掉这一层。
        config.timing.enabled = false
        // 两句之间的短呼吸（≤1.8 秒）直接把上一行的活跃区间接到下一行，
        // 不在换句前原地缩小/模糊一下再滚走——那就是「一顿一顿」的来源。
        config.timing.bridgeShortGap = 1.8
        // 非当前行整体再压一点，配合 `.plusLighter` 的亮度。
        config.inactiveRowOpacity = 0.90
        config.motion.blurRadius = 1.0
        config.motion.maximumBlurRadius = 2.0
        // 换句时渲染器会把刚被换下的那一行「补扫」到行尾，补扫期间它仍按
        // 全亮渲染——听感上就是这一句被换掉后突然亮一下。把补扫窗口压到
        // 一帧量级，让它直接淡出，不再闪白。
        config.motion.catchUpMinimum = 0.02
        config.motion.catchUpMaximum = 0.06
        // 0.5.x 的模糊是四档渐进阶梯，过渡抱够时间才能看到中间态；
        // 0.4 时代「直接跳变」的鬼影问题已经由新的烘焙管线解决。
        config.motion.blurTransition = 0.40
        // 0 = 跟随屏幕刷新率（ProMotion 120Hz 跑满，普通屏 60）。
        // Info.plist 里的 CADisableMinimumFrameDurationOnPhone 已打开，
        // 系统才会把帧率上限放开到 120。
        //
        // 不要锁 60。锁帧会把 preferredFrameRateRange 写成 minimum:1 /
        // preferred:60，系统在滚动时按省电策略压帧，反而比跑满更容易
        // 出现「一段一段」的位移；overscan 和缓存预算也必须留在库的
        // 默认值，烘焙是一次一行的同步操作，缩小预渲染范围等于把更多
        // 行堆到换句那一刻集中烘。
        config.fpsCap = 0
        // 只放宽位图缓存，不动预渲染范围。缓存命中率低时每帧都要在主线程
        // 重新快照一行再送去模糊，换句瞬间多行同时需要重烘就会顶到帧预算。
        config.cacheBudgetBytes = 16 * 1024 * 1024
        baseConfiguration = config
        lyricsView.configuration = config
        lyricsView.automaticDisplayUpdates = true
        lyricsView.onUserScroll = { [weak self] event in
            guard event.phase == .changed else { return }
            self?.onUserScroll?(CGFloat(event.delta))
        }
        relaxHorizontalDrag()
        observeAppearance()
    }

    /// 字号 / 字重来自设置页（歌词页调整），改了立刻生效。
    ///
    /// 只对整页歌词生效。封面下那块小窗（compact）是沉浸页的「一瞥」，
    /// 高度固定 160pt，字号一跟着放大就只塞得下两行、还会把封面挤上去，
    /// 所以它永远用 init 里的固定值，不订阅外观设置。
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
        // 双保险：compact 不接管外观设置。
        guard !compact else { return }
        let config = configuration(lineTimingOnly: lineTimingOnly)
        // 配置没变就别重设：`configuration` 的 didSet 会触发整页重排。
        if lyricsView.configuration != config {
            lyricsView.configuration = config
        }
        // 左右位置这类只改几何的配置，didSet 里的脏检查一旦漏字段就
        // 完全没反应；这里再排一次版，拖动必须立刻可见。
        lyricsView.setNeedsLayout()
    }

    /// 当前字号 / 字重 + 指定的高亮模式。外观设置和歌词本体都会重建
    /// 配置，两边必须走同一个入口，否则后写的一方会把高亮模式冲掉。
    private func configuration(lineTimingOnly: Bool) -> LyricsConfiguration {
        var config = baseConfiguration
        if !compact {
            let settings = SettingsManager.shared
            config.fontSize = settings.lyricsFontSize
            config.fontWeight = settings.lyricsFontWeight
            // 正在唱的那一行落在屏幕多高。
            config.alignPosition = settings.lyricsFocusPosition
            config.showTranslation = settings.showLyricsTranslation
            // 这一页以前固定开着罗马音 / 注音，设置页的「日文歌词读音」
            // 在沉浸页不生效。TTML 会把 <transliteration> 和 ruby 一起带进来，
            // 再不按设置走，用户选了「关闭」也会凭空多一行。
            config.showRomanization = settings.lyricsAnnotation == .romaji
            config.showRuby = settings.lyricsAnnotation == .furigana
        }
        config.highlightMode = .smooth
        config.lineTimingOnly = lineTimingOnly
        if heavyDocument {
            config.motion.blurRadius = 0.6
            config.motion.maximumBlurRadius = 1.2
            config.overscan = 200
            config.renderScale = 0.9
            config.cacheBudgetBytes = 28 * 1024 * 1024
        } else {
            config.overscan = 280
            config.renderScale = 0.95
        }
        if lineTimingOnly {
            // 整行歌词每行都是宽文本，模糊烘焙更贵，半径再收一点。
            config.motion.blurRadius = min(config.motion.blurRadius, 0.7)
            config.motion.maximumBlurRadius = min(config.motion.maximumBlurRadius, 1.4)
        }
        return config
    }

    /// 让横向拖动穿透给外层分页器（歌词 / 评论）。
    ///
    /// 渲染器在 init 里就装好了自己的 `UIPanGestureRecognizer`，它只读
    /// `translation.y`，却会吞掉所有方向的拖动。把 delegate 换成只允许
    /// 纵向开始的那个，水平手势就会失败并让给 TabView。
    private func relaxHorizontalDrag() {
        for case let pan as UIPanGestureRecognizer in lyricsView.gestureRecognizers ?? [] {
            pan.delegate = panGate
        }
    }

    /// 订阅播放器时钟。MelismaKit 自己会在两次采样之间做有界插值，
    /// 所以这里只是「喂采样」，动画仍由它内部的 display link 驱动。
    ///
    /// 时间取 `livePlaybackTime`（直接读 AVPlayer 的当前时间）而不是
    /// `clock.progress`：后者是 0.2 秒一次的粗采样，拿它当锚点会把歌词
    /// 整体压在声音后面，越听越不对。
    func bind(player: PlayerService) {
        // 幂等重装。以前这里 `guard cancellables.isEmpty` 直接返回：
        // TabView 切页、播放页内 push 歌手页、opacity 显隐都会触发
        // onDisappear/onAppear，一旦顺序是「先 onAppear 后 onDisappear」
        // （SwiftUI 在页面转场里很常见），bind 会因已装过而空转，紧接着
        // 的 unbind 又把心跳和全部订阅摘掉——歌词就停在当时那一句，退出
        // 播放页再进才好。这里改成先拆再装，任何顺序都以最后一次为准。
        unbind()
        player.clock.$progress
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        // 暂停/继续必须立刻告诉渲染器。只靠 progress 的话，暂停后
        // progress 不再变化，渲染器仍以为在播放，逐字高亮会自己往前走。
        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        // 缓冲同样要同步。AVPlayer 卡在 waiting 时 `isPlaying` 还是 true，
        // 但音频一个字节都没出来；如果只按 isPlaying 喂时钟，渲染器会继续
        // 用宿主时间外推——歌词逐字往前跑、歌却不响。isBuffering 一变就
        // 把「事实上的播放状态」推过去，让高亮停在原地。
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
    ///
    /// `isAudiblyPlaying` 才是「有没有声音」，不是用户按没按过播放键。
    /// 另外再看一眼播放位置：超过 0.5 秒没前进就当作停住，把 playing 置 false。
    /// AVPlayer 的 `timeControlStatus` 有时已经报 .playing，声音却还没出来
    /// （音频会话切换、输出设备重建、直链被 CDN 拒），这段时间歌词不该跑。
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
        // 平台逐字歌词的偏移恒为 0，这条路径和以前完全一致。
        //
        // 混音引擎不能每拍去读 `livePlaybackTime`：那要从音频队列同步取，
        // 队列忙时会等主线程（就是混音时整页掉帧的原因），返回的还可能是
        // 上一拍的镜像值，歌词就忽前忽后。改用引擎已经发布到主线程的
        // `progress` 外推。
        let time: TimeInterval
        if player.isAutoMixEngaged {
            time = autoMixDisplayTime(player) + installedTTMLShift
        } else {
            time = player.livePlaybackTime + installedTTMLShift
        }
        if abs(time - lastPushedTime) > 0.01 {
            lastPushedTime = time
            lastAdvanceAt = now
        }
        let stalled = player.isPlaying && (now - lastAdvanceAt) > .milliseconds(500)
        let playing = (player.isAudiblyPlaying
            || (player.isPlaying && now < lyricTapSeekUntil)) && !stalled

        // 渲染器内部时钟一旦被某次暂停/缓冲采样锚在旧位置，只靠
        // synchronize 的「差值 > 0.5 秒才当 seek」判断不一定能拉回来：
        // 它要求这次的采样真的送到，且播放状态没在切换。偏差超过 1 秒
        // 就直接强制重锚——宁可跳一下，也不能让逐字高亮停在第一句、
        // 人声已经唱到第五句。用户正在手动浏览时不抢，等他点行或超时回来。
        if cascadeSeekPending, now > cascadeSeekDeadline {
            cascadeSeekPending = false
        }
        // 点击后的跳变门槛放低：相邻两句常常只差零点几秒，用 1 秒的
        // 阈值会漏掉，点完还是硬切。渲染时间取上一帧的时间轴位置
        //（0.5.x 不再暴露 currentMediaTime）。
        let shown = lyricsView.lastFrame?.timeline.time ?? time
        let drift = abs(time - shown)
        if lyricsView.isFollowing, drift > (cascadeSeekPending ? 0.2 : 1.0) {
            let motion: LyricsSeekMotion = cascadeSeekPending ? .cascade : .immediate
            cascadeSeekPending = false
            _ = lyricsView.synchronize(
                time: time, playing: playing, seek: true, motion: motion)
        }
        _ = lyricsView.synchronize(time: time, playing: playing)
        // 暂停状态下渲染器的帧循环不推进：装载/换页后的文档要靠这里
        // 主动画一帧才会上屏，否则暂停时切歌就一直空白。
        if !playing, lyricsView.document?.groups.isEmpty == false,
           !lyricsView.bounds.isEmpty {
            _ = lyricsView.render(at: CACurrentMediaTime())
        }
    }

    /// 混音引擎的显示时间：引擎每 0.2 秒把位置发布到主线程的 `progress`，
    /// 这里只做外推，不再回音频队列取数。节奏与 MeloX 的
    /// `PlaybackTimelineClock` 一致，没有额外的 seek 保持窗口。
    private func autoMixDisplayTime(_ player: PlayerService) -> TimeInterval {
        let measured = player.clock.progress
        let playing = player.isAudiblyPlaying
        let host = CACurrentMediaTime()
        let duration = player.duration
        if !autoMixClockAnchored {
            autoMixClock.reanchor(to: measured, rate: playing ? 1 : 0, at: host)
            autoMixClockAnchored = true
        } else {
            autoMixClock.synchronize(
                to: measured, rate: playing ? 1 : 0, at: host, duration: duration)
        }
        return autoMixClock.position(at: host, duration: duration)
    }

    /// 歌词视图进入 window / 重新可见：补一次装载或同步并主动画一帧。
    /// 「切歌没歌词，滑到评论页再滑回来才有」就是这条路径漏了。
    func hostDidAppear() {
        guard lyricsView.window != nil else { return }
        let size = lyricsView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        lyricsView.setNeedsLayout()
        if lyricsView.document?.groups.isEmpty != false, let last = lastReloadInputs {
            installedLyrics = nil
            installedTTML = nil
            installedTrackKey = nil
            reload(last.lyrics, ttml: last.ttml, duration: last.duration, force: true)
        } else {
            push(PlayerService.shared)
        }
        _ = lyricsView.render(at: CACurrentMediaTime())
    }

    /// 视图尺寸变化（分页器落位、控制栏收放）：只重排，不抢渲染。
    /// 控制栏收放动画每一帧都会改一次高度，这里如果每帧都 refresh+render，
    /// 整页就会在动画期间掉帧；真正的重绘交给渲染器自己的 layoutSubviews。
    func hostLayoutChanged() {
        guard lyricsView.window != nil else { return }
        guard lyricsView.document?.groups.isEmpty == false else { return }
        guard lyricsView.bounds.height > 1 else { return }
        lyricsView.setNeedsLayout()
    }

    func unbind() {
        cancellables.removeAll()
        heartbeat?.invalidate()
        heartbeat = nil
    }

    /// 控制栏收起/展开后焦点位置按新视口比例重算。
    func setChromeHidden(_ hidden: Bool) {
        if !hidden { applyAppearance() }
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
        autoMixClockAnchored = false
        heavyDocument = false
        lyricsView.clear(time: 0, playing: false)
        // 不再调 releaseRenderingResources()：它会把 displayLink 一起
        // invalidate，切歌频繁时弹簧滚动偶尔不再推进。clear 内部已经清了
        // 图形组、位图缓存和布局缓存，足够避免残留。
        // clear 不会立即重绘：这里排一次版，换歌瞬间旧歌词才会真的消失。
        lyricsView.setNeedsLayout()
        lyricsView.layoutIfNeeded()
    }

    /// 歌词、时长或显示选项变化时才重建文档；其余时候只让时钟推进。
    ///
    /// `ttml` 是同一首歌的升级版本：平台逐字先装，TTML 后到就再装一次。
    /// 两者都为空才算真的没词。
    func reload(
        _ lyrics: ParsedLyrics?,
        ttml: TTMLPresentation? = nil,
        duration: TimeInterval,
        force: Bool = false
    ) {
        lastReloadInputs = (lyrics, ttml, duration)
        // 所有权校验：只有播放器认定「这份歌词属于当前这首歌」才允许装载。
        //
        // 切歌是一个多字段、跨异步的交接：currentTrack 先换，lyrics 要等
        // 匹配器返回才落地。任何一次 reload 如果拿到的还是上一首的旧文档，
        // 装进去就会带一整段约一秒的入场动画——用户看到的就是「新歌词
        // 出来时上一首闪了一下」。不归属当前歌的歌词一律只清不装。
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
        // 文档是不是真的换了（不是显示选项变，而是歌词本体变了）。
        // TTML 到达也算换文档：它是同一首歌的第二份时间轴。
        let documentChanged = trackChanged || lyrics != installedLyrics || ttml != installedTTML

        guard force
            || documentChanged
            || abs(duration - installedDuration) > 0.5
            || verbatim != installedVerbatim
            || translation != installedTranslation
        else { return }

        // 上一份文档是不是空的。切歌会先把歌词清成 nil，然后新歌词才到；
        // 那一刻 AVPlayer 往往还没换 item，livePlaybackTime 仍是上一首的
        // 位置——照它装载会把新歌词装到旧时间轴上（看起来像上一首没走）。
        let wasEmpty = installedLyrics == nil
        installedLyrics = lyrics
        installedTTML = ttml
        installedTTMLShift = ttml?.shift ?? 0
        installedDuration = duration
        installedVerbatim = verbatim
        installedTranslation = translation
        installedTrackKey = trackKey

        // 一律读实时位置，别用 0.2 秒粗采样，否则装载时先偏一次。
        // 换歌、或者切歌后的第一份歌词，位置取播放器的目标进度（startPlaying
        // 已经把它设成 0 或恢复点），不能用 livePlaybackTime——那一刻
        // AVPlayer 往往还停在上一首，把新歌词装到旧时间轴上。
        let fresh = trackChanged || wasEmpty
        // 换歌后混音显示时钟要重新锚到新曲的位置，别沿用上一首的锚点。
        if fresh { autoMixClockAnchored = false }
        let ttmlShift = ttml?.shift ?? 0
        let base: TimeInterval = fresh
            ? PlayerService.shared.progress
            : PlayerService.shared.livePlaybackTime
        // 文档时间 = 媒体时间 + 偏移。平台逐字歌词的偏移恒为 0，
        // 这条路径和改动前完全一致。
        let time = base + ttmlShift
        let playing = fresh ? false : PlayerService.shared.isAudiblyPlaying

        guard ttml != nil || (lyrics?.isEmpty == false) else {
            lyricsView.clear(time: time, playing: playing)
            // clear 只把文档置空，不会立即重绘。不排一次版，上一首的歌词
            // 会一直挂在屏幕上，直到新歌词装进来。
            lyricsView.setNeedsLayout()
            lyricsView.layoutIfNeeded()
            return
        }

        // 没有逐字时间就切到「只有行时间」通道：整行按行亮度点亮/压暗，
        // 不做逐字扫光。TTML 按它自己的解码结果判断，别用平台那份的
        // 逐字标记——两者时间轴粒度不一定一样。
        let wantsLineTiming = ttml.map { !$0.document.isWordTimed }
            ?? !(lyrics?.hasWordTiming ?? false)
        // 长歌词降级档：行数一多，滚动时每帧烘焙模糊位图会把主线程顶满，
        // 表现就是整页掉帧、控制栏收放也卡。压缩预渲染范围、降一点
        // 渲染分辨率并放大位图缓存。
        let heavy = (ttml?.document.groups.count ?? lyrics?.lines.count ?? 0) > 60
        if wantsLineTiming != lineTimingOnly || heavy != heavyDocument {
            lineTimingOnly = wantsLineTiming
            heavyDocument = heavy
            let config = configuration(lineTimingOnly: wantsLineTiming)
            if lyricsView.configuration != config {
                lyricsView.configuration = config
            }
        }

        // 换歌/换歌词时先清掉旧文档。install 只是换数据源，上一层已经
        // 烘焙好的位图不会自动消失，新旧两套行叠在一起就是换句时的鬼影。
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
            time: time,
            playing: playing
        )
        if documentChanged {
            // 渲染器常驻后，install 不会自动触发布局：切歌时新歌词装进去了，
            // 但没排一次版就画不出来——表现为「切歌没有歌词，切到评论页再
            // 回来才有」。这里主动排一次，再强制下一帧重排，双保险。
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
            // 行的结束时间必须盖住它最后一个字。yrc 里偶尔出现
            // 「最后一个词比行尾还晚」的情况，行范围先结束，焦点就会
            // 在最后一个字扫完之前切到下一句——看起来就是「没扫完就换句」。
            let lastWordEnd = line.words?.last?.end ?? start
            let end = max(line.end, lastWordEnd, start + 0.25)
            let range = MelismaKit.LyricRange(start, end)

            var words: [MelismaKit.LyricWord] = []
            if verbatim, let timed = line.words, timed.count > 1 {
                words.reserveCapacity(timed.count)
                for (wordIndex, word) in timed.enumerated() {
                    words.append(
                        MelismaKit.LyricWord(
                            id: "\(index)-\(wordIndex)",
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
                // 同一条渲染路径。否则渲染器把它当「整行歌词」，换用另一
                // 套墨色（lineTimed 分支），同一屏上比旁边的逐字行深一截，
                // 换句时一亮一暗，看起来就是闪。
                let characters = Array(line.text)
                let step = (end - start) / Double(characters.count)
                words = characters.enumerated().map { offset, character in
                    MelismaKit.LyricWord(
                        id: "\(index)-\(offset)",
                        text: String(character),
                        range: MelismaKit.LyricRange(
                            start + step * Double(offset),
                            start + step * Double(offset + 1)
                        )
                    )
                }
            } else {
                // 只有行级时间：整行当作一个词，但时间必须铺满整行。
                //
                // 之前压到行首 50 ms，渲染器认为这一行 50 ms 就唱完了：
                // 到点亮一下，随后 highlightLifetime 衰减，整行又暗回去。
                // 铺满 [start, end] 之后，离散高亮会在整行时长里一直保持点亮，
                // 到下一行才交接；`layout.isDynamic` 仍是 false，不会扫光。
                words = [
                    MelismaKit.LyricWord(
                        id: "\(index)",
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
                id: "line-\(index)",
                range: range,
                words: words,
                translations: translations,
                romanizations: romanizations,
                isWordTimed: words.count > 1
            )
            groups.append(MelismaKit.LyricGroup(main: main))
        }

        // 一律按 .word 交给渲染器，哪怕这一行只有一个 50 ms 的词。
        //
        // 用 .line 时，渲染器会把「翻译」当成行级副行，写成不透明的纯白
        // （LayerRenderer 里 `lineTimed ? 1 : darkAlpha`），于是没在唱的那几行
        // 翻译比正文还亮，整页看起来一片白。走 .word 之后副行按 30% 的白
        // 合成、非当前行按动态亮度压暗，正文和翻译才分得开。
        // 行级歌词没有「两个以上带时间的词」，`usesVisualWordTiming`
        // 会判定为 false，仍然按整行布局，不会拆成逐字。
        return MelismaKit.LyricsDocument(
            groups: groups,
            title: "",
            duration: duration,
            diagnostics: [],
            timingMode: .word
        )
    }
}

/// 把 `LyricsView` 挂进 SwiftUI，并在生命周期里维护时钟与文档。
struct MelismaLyricsSurface: View {
    @ObservedObject var model: MelismaLyricsModel
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var settings = SettingsManager.shared
    /// 上下边缘渐隐。渲染器是硬裁的，滚动时行会贴着边界被切掉半截。
    var edgeFade: Bool = true
    /// 控制栏是否已收起。收起后歌词区变高，需要补偿聚焦位。
    var chromeHidden: Bool = false
    /// 底部完全不透明的位置（0…1）。控制栏收起、歌词向下延伸时调到
    /// 0.92，让多出来的几句保持全亮，只在最底边渐隐。
    var bottomOpaque: CGFloat = 0.86
    /// 底部完全透明的位置（0…1）。控制栏收起后下移，屏幕底只留一条细渐隐。
    var bottomFadeEnd: CGFloat = 0.97
    /// 手动拖动歌词：正值向下、负值向上。
    var onUserScroll: ((CGFloat) -> Void)? = nil
    /// 点歌词行（跳转）时回调。
    var onLyricTap: (() -> Void)? = nil
    /// 这一块歌词是否在前台可见。不可见时停掉渲染器的帧循环，
    /// 重新可见时补一帧，避免封面页/评论页空转发显示链接。
    var active: Bool = true

    var body: some View {
        MelismaLyricsHost(
            view: model.lyricsView,
            onUpdate: { [model] _ in
                // 不能同步装：updateUIView 在 SwiftUI 的布局过程里，install
                // 会同步做布局+渲染，重入布局会直接把界面卡死。挪到本轮
                // 更新结束后再装（reload 内部判重）。
                Task { @MainActor in
                    model.reload(player.lyrics, ttml: player.lyricTTML,
                                 duration: player.duration)
                }
            },
            onAppear: { [model] in model.hostDidAppear() },
            onLayout: { [model] in model.hostLayoutChanged() }
        )
            .background(Color.clear)
            .mask {
                if edgeFade {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.08),
                            // 底部渐隐：默认 0.86，控制栏收起、歌词延伸时
                            // 宿主会把它下移到 0.92，让多出
                            // 来的几句保持全亮，只在最底边淡出。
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
                // 不要 force：页面反复展开/收起时，强制重装会重放入场动画，
                // 看起来像歌词整块「闪一下」。内部会按 trackKey + 歌词内容判重。
                model.reload(
                    player.lyrics, ttml: player.lyricTTML, duration: player.duration)
            }
            .onChange(of: active) { value in
                model.lyricsView.automaticDisplayUpdates = value
                if value {
                    model.lyricsView.setNeedsLayout()
                }
            }
            // 不在 onDisappear 里 unbind：TabView 切到评论页也会触发它，
            // 而回程的 onAppear 可能先到。订阅和心跳保留，页面真正销毁时
            // model 释放、sink 自动取消，心跳也会在下一拍自行停掉。
            .onReceive(player.$currentTrack) { _ in
                // 换歌必须「先清后装」在同一个调用里完成。分开两次
                // （onReceive 里 hardReset、另一处 reload）一旦顺序反过来，
                // 旧图层清掉了、新文档却没人装，屏幕就空着等下一次事件。
                model.hardReset()
                model.reload(
                    player.lyrics, ttml: player.lyricTTML,
                    duration: player.duration, force: true)
            }
            .onReceive(player.$lyrics) { lyrics in
                // 显式传 nil：`@Published` 是 willSet 语义，此刻
                // `player.lyricTTML` 还是上一份。发布新词时播放器紧接着
                // 会把 TTML 清掉并单独发一次，由下面的订阅接手。
                model.reload(lyrics, ttml: nil, duration: player.duration)
            }
            .onChange(of: chromeHidden) { hidden in
                model.setChromeHidden(hidden)
            }
            .onReceive(player.$lyricTTML) { ttml in
                // 后台升级完成：同一首歌内二次装载。所有权、时间轴都走
                // reload 里那套校验，换歌期间到达的旧结果会被丢掉。
                model.reload(player.lyrics, ttml: ttml, duration: player.duration)
            }
    }

}

/// 把 `LyricsView` 放进一个带生命周期的容器。
///
/// 分页器把歌词页滑走再滑回来、播放页重新出现时，`didMoveToWindow` /
/// `layoutSubviews` 是唯一必然发生的信号；只靠 SwiftUI 的 onAppear 与
/// 心跳，装进去的文档可能一直没人画——用户看到的就是「切歌没歌词，
/// 去评论区滑一下再回来才有」。
private struct MelismaLyricsHost: UIViewRepresentable {
    let view: LyricsView
    let onUpdate: (LyricsView) -> Void
    let onAppear: () -> Void
    let onLayout: () -> Void

    func makeUIView(context: Context) -> Container {
        let container = Container()
        container.backgroundColor = .clear
        container.clipsToBounds = true
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        container.onAppear = onAppear
        container.onLayout = onLayout
        if view.superview !== container {
            container.addSubview(view)
        }
        view.frame = container.bounds
        onUpdate(view)
    }

    final class Container: UIView {
        var onAppear: (() -> Void)?
        var onLayout: (() -> Void)?
        private var lastSize = CGSize.zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            onAppear?()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            subviews.first?.frame = bounds
            guard bounds.size != lastSize else { return }
            lastSize = bounds.size
            onLayout?()
        }
    }
}

/// 混音引擎的显示时钟（MeloX `PlaybackTimelineClock` 同款）。
/// 引擎把位置发布成 0.2 秒一拍的粗采样，这里按死区 / 单向修正磨平，
/// 保证喂给渲染器的时间连续、不倒退。
private struct AutoMixLyricsClock {
    private var anchorMedia: TimeInterval = 0
    private var anchorHost: CFTimeInterval = 0
    private var rate: Double = 0
    private var anchored = false

    private static let jitterDeadband: TimeInterval = 0.045
    private static let hardReanchor: TimeInterval = 0.35
    private static let forwardGain: Double = 0.25
    private static let backwardHoldThreshold: TimeInterval = 0.10
    private static let backwardHoldGain: Double = 0.25
    private static let maximumBackwardHold: TimeInterval = 0.03

    mutating func reanchor(to position: TimeInterval, rate: Double, at host: CFTimeInterval) {
        anchorMedia = position.isFinite ? max(position, 0) : 0
        self.rate = rate.isFinite ? max(rate, 0) : 0
        anchorHost = host
        anchored = true
    }

    func position(at host: CFTimeInterval, duration: TimeInterval) -> TimeInterval {
        let elapsed = max(host - anchorHost, 0)
        let estimated = max(anchorMedia + elapsed * rate, 0)
        guard duration.isFinite, duration > 0 else { return estimated }
        return min(estimated, duration)
    }

    mutating func synchronize(
        to measured: TimeInterval,
        rate newRate: Double,
        at host: CFTimeInterval,
        duration: TimeInterval
    ) {
        let measured = measured.isFinite ? max(measured, 0) : 0
        let newRate = newRate.isFinite ? max(newRate, 0) : 0
        guard anchored else {
            reanchor(to: measured, rate: newRate, at: host)
            return
        }
        guard newRate > 0, rate > 0, abs(newRate - rate) < 0.001 else {
            reanchor(to: measured, rate: newRate, at: host)
            return
        }
        let predicted = position(at: host, duration: duration)
        let delta = measured - predicted
        if abs(delta) <= Self.jitterDeadband { return }
        if abs(delta) > Self.hardReanchor {
            reanchor(to: measured, rate: newRate, at: host)
            return
        }
        if delta > 0 {
            reanchor(to: predicted + delta * Self.forwardGain, rate: newRate, at: host)
        } else if -delta > Self.backwardHoldThreshold {
            let hold = min(
                (-delta - Self.backwardHoldThreshold) * Self.backwardHoldGain,
                Self.maximumBackwardHold)
            anchorMedia = predicted
            rate = newRate
            anchorHost = host + hold
        }
    }
}

/// 只放行纵向拖动的 pan；横向的交还给外层 TabView（歌词 ↔ 评论）。
private final class VerticalPanGate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.y) >= abs(velocity.x)
    }
}

/// 封面下方那块歌词窗：和全屏歌词共用同一个渲染器，只是矮一些。
///
/// 之前这里用的是自绘的两行 Text，所以只有「当前行 / 下一行」、没有逐字、
/// 也不是真正的滚动。换成 MelismaKit 之后，滚动、逐字、焦点放大、模糊
/// 全部跟全屏歌词页一致。点一下进全屏。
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
#endif
