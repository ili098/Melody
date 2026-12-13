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
    /// 控制栏可见时歌词视图的高度，用于收起后的聚焦位补偿。
    private var visibleAlignHeight: CGFloat = 0
    private var chromeIsHidden = false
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
    private var installedAt = ContinuousClock.now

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
                // 先记播放意图：seek 会让 AVPlayer 短暂进入 loading，
                // isPlaying 变 false，晚一步取就会把「正在播放」记错。
                let wasPlaying = PlayerService.shared.isAudiblyPlaying
                self.onLyricTap?()
                self.cascadeSeekPending = true
                self.cascadeSeekDeadline = ContinuousClock.now + .seconds(2)
                // 渲染器给的是文档时间；TTML 平移过时，播放器要的是
                // 真实媒体时间，得把偏移扣回去，否则点哪跳哪都差一截。
                self.onSeek?(time - self.installedTTMLShift)
                // 关键：立刻按目标时间做一次级联同步，不能等 0.2 秒心跳。
                // 之前只置 pending，播放器已经跳到新位置、渲染器还停在
                // 旧时间轴，下一拍才追——看起来就是歌词「瞬移」。
                // 顺序也和 MeloX 一致：先 seek，再 synchronize。
                _ = self.lyricsView.synchronize(
                    time: max(0, time),
                    playing: wasPlaying,
                    seek: true,
                    motion: .cascade
                )
                if !wasPlaying && !self.lyricsView.bounds.isEmpty {
                    _ = self.lyricsView.render(at: CACurrentMediaTime())
                }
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
        // MeloX 用的是 0.34 的回弹：点击跳句时级联滑过去更稳，不会像
        // 0.6 那样冲过头再弹一下，看起来就是「瞬移 + 回弹」。
        config.springBounce = 0.34
        config.showTranslation = true
        config.showRomanization = true
        config.showRuby = true
        // 三个点的间奏指示器默认只有正文的 1.15 倍，实机上太小、
        // 几乎看不出那里是「等一拍」。
        config.interludeDotScale = 1.9
        // 恢复 MelismaKit 原版：间奏点只在两行之间占一个槽位，不接管焦点，
        // 也不把滚动中心挪到三个点上。之前「间奏即焦点」那次改动会让整页
        // 在间奏时多滚一段，已按原版行为撤回。
        config.interludeTakesFocus = false
        config.palette.mainActive = .white
        // 对齐 MeloX：非当前行压到 0.26，当前行纯白 + 发光，亮暗对比拉开，
        // 逐字扫过去才明显。之前 0.45 太亮，整屏都「白着」，看不出逐字。
        config.palette.mainInactive = LyricsColor(1, 1, 1, alpha: 0.26)
        config.palette.lineTimingInactive = LyricsColor(1, 1, 1, alpha: 0.26)
        // 和 MeloX 一样用白色透明度叠在背景上，而不是一块死的灰蓝色；
        // 流动光影 / 封面渐变都能从歌词底下透出来，逐字高亮才有「发光」
        // 的感觉。emphasisGlow 只作用于当前强调的那一行。
        config.palette.emphasisGlow = .white
        config.palette.backgroundActive = LyricsColor(1, 1, 1, alpha: 0.86)
        config.palette.backgroundInactive = LyricsColor(1, 1, 1, alpha: 0.55)
        config.palette.backgroundKaraoke = LyricsColor(1, 1, 1, alpha: 0.90)
        // MeloX：整层 plusLighter 叠加时，0.88 比 1.0 更耐看，暗行不会
        // 被抬成灰白，当前行的逐字扫光又足够亮。
        config.blendOpacity = 0.88
        config.glow = true
        config.glowRadiusScale = 1.2
        // 不要把「刚唱完、还在前景缓冲段里」的行继续按全亮渲染：
        // 那会让夹在两句之间的短句（只有几个字）也整行发白，看起来像
        // 非当前行被选中。当前行之外一律走暗色。
        config.preserveCompletedHighlight = false
        // 翻译沿用正文的墨色（mainActive，纯白），不再是偏蓝的灰调；
        // 亮度由渲染器按所在行算并封顶 0.3——当前行还是原来的 0.3，
        // 未播放行跟着原文一起压暗，不会反过来比原文更亮。
        config.palette.translation = LyricsColor(1, 1, 1, alpha: 0.26)
        config.palette.lineTimingSubInactive = LyricsColor(1, 1, 1, alpha: 0.56)
        config.motion.blurRadius = 1.0
        config.motion.maximumBlurRadius = 2.0
        // 换句时渲染器会把刚被换下的那一行「补扫」到行尾，补扫期间它仍按
        // 全亮渲染——听感上就是这一句被换掉后突然亮一下。把补扫窗口压到
        // 一帧量级，让它直接淡出，不再闪白。
        config.motion.catchUpMinimum = 0.02
        config.motion.catchUpMaximum = 0.06
        // 模糊行是烘焙位图，iOS 上每帧只烘一行。半径如果按 0.2 秒渐变，
        // 换句时几行会连续重烘、旧位图又以 0.2 秒淡出——两层叠在一起就是
        // 偶发的鬼影。直接跳到目标半径，每行一次烘完，不留中间态。
        config.motion.blurTransition = 0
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
        lyricsView.onUserScrollDelta = { [weak self] delta in
            self?.onUserScroll?(delta)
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
        lyricsView.configuration = configuration(lineTimingOnly: lineTimingOnly)
        // 左右位置这类只改几何的配置，didSet 里的脏检查一旦漏字段就
        // 完全没反应；这里再强制排一次，拖动必须立刻可见。
        lyricsView.refreshLayout()
    }

    /// 当前字号 / 字重 + 指定的高亮模式。外观设置和歌词本体都会重建
    /// 配置，两边必须走同一个入口，否则后写的一方会把高亮模式冲掉。
    private func configuration(lineTimingOnly: Bool) -> LyricsConfiguration {
        var config = baseConfiguration
        if !compact {
            let settings = SettingsManager.shared
            config.fontSize = settings.lyricsFontSize
            config.fontWeight = settings.lyricsFontWeight
            // 对唱左右两列各自贴边；默认 20pt，正好落在顶部操作按钮的
            // 安全边距下面。普通歌词不吃这两个值。
            config.duetLeftInset = settings.duetLeftInset
            config.duetRightInset = settings.duetRightInset
            // 正在唱的那一行落在屏幕多高；控制栏收起时会按高度比反算。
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
        // 心跳对账：只要播放器这份词/轨道/TTML 与渲染器记录不一致，就重装。
        // 不校验 lyricsTrackID：MeloX 同样不做归属校验，页面切换、对象被
        // 替换时一旦对不上就会「有词但永远空白」。切歌前 startPlayback 已经
        // 先把 lyrics 清成 nil，这里不会把上一首的词装到新歌上。
        if player.lyrics?.isEmpty == false || player.lyricTTML != nil {
            let trackKey = player.currentTrack.map { "\($0.id)" } ?? ""
            // 被消毒判死的 TTML 不能参与比较：`installedTTML` 只记真正装进去
            // 的那份，拿原始值来对账会让心跳每 0.2 秒重装一次同一份歌词。
            let usableTTML = player.lyricTTML.flatMap {
                Self.isRenderable($0.document) ? $0 : nil
            }
            if lyricsView.document?.groups.isEmpty != false
                || installedLyrics != player.lyrics
                || installedTrackKey != trackKey
                || installedTTML != usableTTML {
                reload(
                    player.lyrics,
                    ttml: usableTTML,
                    duration: player.duration,
                    force: true)
                return
            }
        }
        // 控制栏可见期间持续记录视图高度；隐藏后冻结在最后值。
        // 渲染器拿它当焦点参考高度，视口变高焦点也钉在原像素上。
        if !chromeIsHidden {
            let height = lyricsView.bounds.height
            if height > 1 { visibleAlignHeight = height }
        }
        lyricsView.focusReferenceHeight = visibleAlignHeight
        let now = ContinuousClock.now
        // TTML 与基准版本整体差一个前奏时，文档时间 = 播放时间 + 偏移。
        // 平台逐字歌词的偏移恒为 0，这条路径和以前完全一致。
        var time = player.livePlaybackTime + installedTTMLShift
        // 切歌后的第 1.5 秒不用 live：AVPlayer 的 currentTime 往往还停在
        // 上一首（例如 3:40），拿它推文档会直接越过新歌词末尾，整首都是
        // 空的，直到播完。这段时间用播放器目标进度（已被 startPlaying
        // 重置为 0/恢复点）。
        if now - installedAt < .seconds(1.5) {
            time = player.progress + installedTTMLShift
        }
        // 兜底：live 仍可能长期卡在上一首的超大值。文档结束时间明显小于
        // 当前时间、而目标进度还在文档内时，以目标进度为准，别整首空白。
        if let duration = lyricsView.document?.duration, duration > 0,
           time > duration + 0.5,
           player.progress + installedTTMLShift <= duration {
            time = player.progress + installedTTMLShift
        }
        if !time.isFinite { time = 0 }
        if abs(time - lastPushedTime) > 0.01 {
            lastPushedTime = time
            lastAdvanceAt = now
        }
        let stalled = player.isPlaying && (now - lastAdvanceAt) > .milliseconds(500)
        let playing = player.isAudiblyPlaying && !stalled

        // 渲染器内部时钟一旦被某次暂停/缓冲采样锚在旧位置，只靠
        // synchronize 的「差值 > 0.5 秒才当 seek」判断不一定能拉回来：
        // 它要求这次的采样真的送到，且播放状态没在切换。偏差超过 1 秒
        // 就直接强制重锚——宁可跳一下，也不能让逐字高亮停在第一句、
        // 人声已经唱到第五句。用户正在手动浏览时不抢，等他点行或超时回来。
        if cascadeSeekPending, now > cascadeSeekDeadline {
            cascadeSeekPending = false
        }
        // 点击后的跳变门槛放低：相邻两句常常只差零点几秒，用 1 秒的
        // 阈值会漏掉，点完还是硬切。
        let drift = abs(time - lyricsView.currentMediaTime)
        // 点击跳转期间由 onSeek 里的那次 synchronize 独占动画：心跳如果
        // 也来一发立即同步，会把刚起步的 cascade 直接锚死在终点，
        // 表现出来还是「瞬移」。pending 的 2 秒内只喂时钟、不重同步。
        if !cascadeSeekPending, lyricsView.isFollowing, drift > 1.0 {
            let motion: LyricsSeekMotion = cascadeSeekPending ? .cascade : .immediate
            cascadeSeekPending = false
            _ = lyricsView.synchronize(
                time: time, playing: playing, seek: true, motion: motion)
        }
        if !cascadeSeekPending {
            _ = lyricsView.synchronize(time: time, playing: playing)
        }
        // 文档已装好但 display link 没跑起来（切歌瞬间被隐藏、视图刚进
        // window、bounds 刚从 0 变成有效），这里兜底。播放中必须把帧循环
        // 唤醒：增量排版要靠它一帧一帧铺完，只画一帧会停在「只排好第一行」
        // 的状态，屏幕上看起来还是空白。
        if lyricsView.document?.groups.isEmpty == false,
           !lyricsView.bounds.isEmpty {
            if playing, !lyricsView.isDisplayUpdateRunning {
                lyricsView.refreshLayout()
            }
            _ = lyricsView.render(at: CACurrentMediaTime())
        }
    }

    func unbind() {
        cancellables.removeAll()
        heartbeat?.invalidate()
        heartbeat = nil
    }

    /// 换歌前的硬重置：把渲染器里的旧图层、旧位图缓存全部丢掉。
    /// `clear` 只拆图层，烘焙缓存还在；同一块区域复用缓存时，上一首的
    /// 高亮残影会跟着新歌词一起浮上来——也就是换歌时那一下「鬼影」。
    /// 控制栏收起后歌词区会变高，按比例把 alignPosition 反算，
    /// 让正在唱的那句停在收起前的同一绝对高度。
    func setChromeHidden(_ hidden: Bool) {
        chromeIsHidden = hidden
        // visibleAlignHeight 不清零：它恒等于「最近一次控制栏可见时的
        // 视口高度」，显示/隐藏两个状态都用它做焦点参考，位置不漂。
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
        lyricsView.clear(time: 0, playing: false)
        // 不再调 releaseRenderingResources()：它会把 displayLink 一起
        // invalidate，切歌频繁时弹簧滚动偶尔不再推进。clear 内部已经清了
        // 图形组、位图缓存和布局缓存，足够避免残留。
        // clear 不会立即重绘：这里排一次版，换歌瞬间旧歌词才会真的消失。
        // 不要 layoutIfNeeded——这里可能正处在 SwiftUI 的更新/布局阶段。
        lyricsView.setNeedsLayout()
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
        let verbatim = SettingsManager.shared.verbatimLyrics
        let translation = SettingsManager.shared.showLyricsTranslation
        let trackKey = PlayerService.shared.currentTrack.map { "\($0.id)" } ?? ""
        let trackChanged = trackKey != installedTrackKey
        // 渲染器里实际有没有文档。clear / 视图重建之后 document 会变成
        // nil，但 installedLyrics 还记着上一份——只看 installedLyrics
        // 会误判「已经装过」直接 return，屏幕就一直空着。这是切歌后
        // 歌词不出现的根因之一。
        let rendererEmpty = lyricsView.document == nil
            || (lyricsView.document?.groups.isEmpty ?? true)
        // 文档是不是真的换了（不是显示选项变，而是歌词本体变了）。
        // TTML 到达也算换文档：它是同一首歌的第二份时间轴。
        let documentChanged = trackChanged || rendererEmpty
            || lyrics != installedLyrics || ttml != installedTTML

        guard force
            || documentChanged
            || abs(duration - installedDuration) > 0.5
            || verbatim != installedVerbatim
            || translation != installedTranslation
        else { return }

        // 渲染器内部会把行高、像素宽高从 Double 转 Int，任何 NaN / inf /
        // 超大值都会直接 trap（表现就是打开歌词页闪退）。TTML 只要有一行
        // 时间不合法就整份丢弃，退回平台解析结果；时间本身再兜一次。
        let ttml: TTMLPresentation? = ttml.flatMap { candidate in
            Self.isRenderable(candidate.document) ? candidate : nil
        }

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
        let ttmlShift = ttml?.shift ?? 0
        let base: TimeInterval = fresh
            ? PlayerService.shared.progress
            : PlayerService.shared.livePlaybackTime
        // 文档时间 = 媒体时间 + 偏移。平台逐字歌词的偏移恒为 0，
        // 这条路径和改动前完全一致。
        let rawTime = base + ttmlShift
        let time = rawTime.isFinite ? max(0, rawTime) : 0
        // 装文档时按真实播放状态喂，别因为「切歌后第一份歌词」就固定
        // 传 false：那会让渲染器停在暂停态，等下一次 0.2 秒心跳才动。
        let playing = PlayerService.shared.isAudiblyPlaying

        guard ttml != nil || (lyrics?.isEmpty == false) else {
            lyricsView.clear(time: time, playing: playing)
            // clear 只把文档置空，不会立即重绘。不排一次版，上一首的歌词
            // 会一直挂在屏幕上，直到新歌词装进来。
            lyricsView.setNeedsLayout()
            return
        }

        // 没有逐字时间就切到「只有行时间」通道：整行按行亮度点亮/压暗，
        // 不做逐字扫光。TTML 按它自己的解码结果判断，别用平台那份的
        // 逐字标记——两者时间轴粒度不一定一样。
        let wantsLineTiming = ttml.map { !$0.document.isWordTimed }
            ?? !(lyrics?.hasWordTiming ?? false)
        if wantsLineTiming != lineTimingOnly {
            lineTimingOnly = wantsLineTiming
            lyricsView.configuration = configuration(lineTimingOnly: wantsLineTiming)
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
            return
        }

        // 所有文档都从这一个入口进渲染器：先消毒再装载。丢掉时间非法的行、
        // 把时间夹进可渲染区间，避免渲染器内部把 Double 转 Int 时 trap。
        guard let safe = Self.sanitized(document, fallbackDuration: duration) else {
            lyricsView.clear(time: time, playing: playing)
            lyricsView.setNeedsLayout()
            return
        }

        // 不在 SwiftUI 的更新阶段里强行 layoutIfNeeded：`updateUIView` 本身
        // 就在宿主视图的布局过程中，重入布局会直接把 App 打崩（打开歌词页
        // 闪退就是这么来的）。`install` 内部已经会在 bounds 有效时渲染一帧、
        // 并唤醒 display link；剩下的交给心跳兜底。
        lyricsView.install(
            document: safe,
            time: time,
            playing: playing
        )
        installedAt = .now
    }

    /// 文档能不能安全交给渲染器：所有主行、词范围都是有限值，且时长合理。
    private static func isRenderable(_ document: MelismaKit.LyricsDocument) -> Bool {
        guard !document.groups.isEmpty else { return false }
        return document.groups.allSatisfy { group in
            group.main.range.start.isFinite
                && group.main.range.end.isFinite
                && group.main.range.duration < 86_400
                && group.main.words.allSatisfy {
                    $0.range.start.isFinite && $0.range.end.isFinite
                }
        }
    }

    /// 把文档的时间夹进 [0, 24h] 并保证 end 不早于 start。
    ///
    /// 渲染器会把行高、像素宽高从 Double 转成 Int，`Int(Double.nan)` 和
    /// `Int(1e300)` 都会直接 trap；只要时间不干净，打开歌词页就是闪退。
    /// 这里宁可丢掉一行，也不能把整页炸掉。
    private static func sanitized(
        _ document: MelismaKit.LyricsDocument,
        fallbackDuration: TimeInterval
    ) -> MelismaKit.LyricsDocument? {
        let limit = 86_400.0
        func range(_ value: MelismaKit.LyricRange) -> MelismaKit.LyricRange? {
            guard value.start.isFinite, value.end.isFinite else { return nil }
            let start = min(max(value.start, 0), limit)
            let end = min(max(value.end, start + 0.01), limit + 1)
            return MelismaKit.LyricRange(start, end)
        }
        func words(_ value: [MelismaKit.LyricWord]) -> [MelismaKit.LyricWord] {
            value.compactMap { word in
                guard let wordRange = range(word.range) else { return nil }
                var copy = word
                copy.range = wordRange
                return copy
            }
        }
        func layers(_ value: [MelismaKit.LyricTextLayer]) -> [MelismaKit.LyricTextLayer] {
            value.map { layer in
                var copy = layer
                copy.words = words(layer.words)
                return copy
            }
        }
        func line(_ value: MelismaKit.LyricLine) -> MelismaKit.LyricLine? {
            guard let lineRange = range(value.range) else { return nil }
            var copy = value
            copy.range = lineRange
            copy.words = words(value.words)
            copy.translations = layers(value.translations)
            copy.romanizations = layers(value.romanizations)
            return copy
        }

        var groups: [MelismaKit.LyricGroup] = []
        groups.reserveCapacity(document.groups.count)
        for group in document.groups {
            guard let main = line(group.main) else { continue }
            groups.append(
                MelismaKit.LyricGroup(
                    main: main,
                    background: group.background.flatMap(line)))
        }
        guard !groups.isEmpty else { return nil }

        let rawDuration = document.duration.isFinite ? document.duration : fallbackDuration
        let duration = rawDuration.isFinite ? min(max(rawDuration, 0), limit) : 0
        return MelismaKit.LyricsDocument(
            groups: groups,
            title: document.title,
            duration: duration,
            diagnostics: document.diagnostics,
            timingMode: document.timingMode,
            metadata: document.metadata
        )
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

    var body: some View {
        MelismaKitViewRepresentable(view: model.lyricsView) { [model] _ in
            // SwiftUI 刷新必达：player 的歌/词/TTML 任一变化都会让本视图
            // 重算并走到这里。装载不再依赖订阅链的时序，哪一环漏了也能
            // 在下一拍补上（reload 内部判重，重复调用无副作用）。
            model.reload(player.lyrics, ttml: player.lyricTTML, duration: player.duration)
        }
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
                model.bind(player: player)
                // 不要 force：页面反复展开/收起时，强制重装会重放入场动画，
                // 看起来像歌词整块「闪一下」。内部会按 trackKey + 歌词内容判重。
                model.reload(
                    player.lyrics, ttml: player.lyricTTML, duration: player.duration)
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
