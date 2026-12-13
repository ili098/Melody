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
    /// 点击跳转那一刻是否在播放。pending 期间沿用它，避免 seek 的 loading
    /// 把逐字状态来回翻。
    private var cascadePlaying = false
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
    /// 长歌词（行数多）时降级模糊/预渲染参数，避免弹簧滚动掉帧。
    private var heavyDocument = false
    /// 当前装的 TTML 的轻量指纹。整份文档做深比较太贵，心跳里只比指纹。
    private var installedTTMLKey = ""
    /// 渲染器里这份文档属于哪首歌。换歌时必须强制重装、并按目标进度定位，
    /// 否则 `livePlaybackTime` 还停在上一首，新歌词会被装到旧时间轴上——
    /// 表现就是「这首歌没歌词」或者整首错位。
    private var installedTrackKey: String?
    /// 防重入：install 会同步布局+渲染，不能在自己的更新里再被调一次。
    private var isReloading = false
    /// 歌词页是否在前台。和 MeloX 的 active 一样：不可见时不跑帧循环。
    private var isActive = true
    private var lastSyncTime: TimeInterval = 0
    private var lastSyncPlaying = false
    /// 宿主视图最近一次布局的尺寸，用来判断是否需要重排。
    private var hostSize = CGSize.zero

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
                // 顺序和 MeloX 一致：先 seek，再 synchronize。
                let wasPlaying = PlayerService.shared.isAudiblyPlaying
                self.onLyricTap?()
                self.cascadePlaying = wasPlaying
                self.cascadeSeekPending = true
                self.cascadeSeekDeadline = ContinuousClock.now + .seconds(2)
                // 渲染器给的是文档时间；TTML 平移过时，播放器要的是
                // 真实媒体时间，得把偏移扣回去，否则点哪跳哪都差一截。
                self.onSeek?(time - self.installedTTMLShift)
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
        // MeloX 用 0.34：点击跳句时级联滑过去更稳，不会冲过头再弹一下。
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
        // 对齐 MeloX：非当前行压到 0.26，当前行纯白 + 发光，亮暗对比拉开。
        config.palette.mainInactive = LyricsColor(1, 1, 1, alpha: 0.26)
        config.palette.lineTimingInactive = LyricsColor(1, 1, 1, alpha: 0.26)
        config.palette.emphasisGlow = .white
        config.palette.backgroundActive = LyricsColor(1, 1, 1, alpha: 0.86)
        config.palette.backgroundInactive = LyricsColor(1, 1, 1, alpha: 0.55)
        config.palette.backgroundKaraoke = LyricsColor(1, 1, 1, alpha: 0.90)
        config.blendOpacity = 0.88
        config.glow = true
        config.glowRadiusScale = 1.2
        // 不要把「刚唱完、还在前景缓冲段里」的行继续按全亮渲染：
        // 那会让夹在两句之间的短句（只有几个字）也整行发白，看起来像
        // 非当前行被选中。当前行之外一律走暗色。
        config.preserveCompletedHighlight = false
        // 翻译沿用正文的墨色（主行当前色），亮度由渲染器按所在行算。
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
        // 长歌词 / 整行歌词的降级档：弹簧滚动时每帧都要烘焙模糊位图，
        // 行数一多主线程直接顶到帧预算。这里压缩预渲染范围、降低烘焙
        // 分辨率并放大缓存，肉眼几乎看不出差别，掉帧会明显好转。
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
            // 整行歌词每行都是宽文本，模糊烘焙比逐字行更贵，半径再收一点。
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
        guard isActive else { return }
        // 自愈：词已经发布、归属也对，但渲染器里一份文档都没有——说明
        // 装载链路被跳过了（换歌 / 混音交接时 updateUIView 与订阅交错，
        // 有概率整次 reload 被吞掉）。0.2 秒一拍的心跳里按播放器当前状态
        // 强制补装，下一首不会一直空白到退出播放页再进来。
        if player.lyrics?.isEmpty == false,
           player.lyricsTrackID == player.currentTrack?.id,
           lyricsView.document?.groups.isEmpty != false {
            installedLyrics = nil
            installedTTML = nil
            installedTTMLKey = ""
            installedTrackKey = nil
            reload(player.lyrics, ttml: player.lyricTTML, duration: player.duration)
            return
        }
        // 控制栏可见期间持续记录视图高度；隐藏后冻结在最后值。
        // 渲染器拿它当焦点参考高度，视口变高焦点也钉在原像素上。
        if !chromeIsHidden {
            let height = lyricsView.bounds.height
            if height > 1 { visibleAlignHeight = height }
        }
        lyricsView.focusReferenceHeight = visibleAlignHeight
        let now = ContinuousClock.now
        if cascadeSeekPending, now > cascadeSeekDeadline {
            cascadeSeekPending = false
        }
        // 点击跳转后的两秒内用目标进度（seek 已经把 progress 设成目标值），
        // 不用 AVPlayer 的当前时间：后者在 seek 落地前还停在旧位置，会被
        // 判成一次大跳变，刚起步的 cascade 直接被锚死——就是点完「抽搐」。
        var time = (cascadeSeekPending ? player.progress : player.livePlaybackTime)
            + installedTTMLShift
        // 兜底：live 仍可能卡在上一首的超大值，目标进度还在文档内就用目标值。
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
        // 点歌词后的两秒内，播放状态沿用点击那一刻（MeloX 的 lyricTapRevision
        // 同理）：seek 会让 AVPlayer 短暂进入 loading，若这里跟着翻成 false，
        // 逐字高亮就会「停—跑—停」地抽。
        let pendingTap = cascadeSeekPending
        let stalled = !pendingTap && player.isPlaying
            && (now - lastAdvanceAt) > .milliseconds(500)
        let playing = pendingTap ? cascadePlaying : (player.isAudiblyPlaying && !stalled)
        lastSyncTime = time
        lastSyncPlaying = playing

        // 文档对账（MeloX 的 changed 判定）：歌词内容、TTML 指纹或时长
        // 变了才重装；渲染器空着也必须补装。其余时候只 synchronize。
        let hasLyrics = player.lyrics?.isEmpty == false || player.lyricTTML != nil
        let rendererEmpty = lyricsView.document?.groups.isEmpty != false
        if (hasLyrics && rendererEmpty)
            || player.lyrics != installedLyrics
            || Self.ttmlKey(player.lyricTTML) != installedTTMLKey
            || abs(player.duration - installedDuration) > 0.5 {
            reload(
                player.lyrics,
                ttml: player.lyricTTML,
                duration: player.duration)
            return
        }

        // 不再自己判 drift、抢着 seek：交给 synchronize 内部的跳变判定。
        // 心跳每拍一发 seek 才是「点完一直抽」的来源。
        _ = lyricsView.synchronize(time: time, playing: playing)
        // 暂停时帧循环不推进，装载/换页后主动画一帧。
        if !playing, lyricsView.document?.groups.isEmpty == false,
           !lyricsView.bounds.isEmpty {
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
        installedTTMLKey = ""
        installedTTMLShift = 0
        installedTrackKey = nil
        cascadeSeekPending = false
        installedDuration = -1
        lastPushedTime = -1
        lastAdvanceAt = .now
        lyricsView.clear(time: 0, playing: false)
        lyricsView.setNeedsLayout()
    }

    /// 歌词、时长或显示选项变化时才重建文档；其余时候只让时钟推进。
    ///
    /// 装载前先做归属校验：切歌/混音交接期间播放器会先撤词再发新词，
    /// 任何一次 reload 拿到不属于当前这首歌的文档都只清不装。
    func reload(
        _ lyrics: ParsedLyrics?,
        ttml: TTMLPresentation? = nil,
        duration: TimeInterval
    ) {
        guard !isReloading else { return }
        isReloading = true
        defer { isReloading = false }
        // 所有权校验：只有播放器认定「这份歌词属于当前这首歌」才允许装载。
        // 切歌是多个字段、跨异步的交接：currentTrack 先换，lyrics 要等匹配
        // 器返回才落地。任何一次 reload 如果拿到上一首的旧文档，装进去就会
        // 把新歌词定位到旧时间轴上——看起来就是「切过来没有歌词」。
        let currentID = PlayerService.shared.currentTrack?.id
        let owned = PlayerService.shared.lyricsTrackID == currentID
        guard owned else {
            installedLyrics = nil
            installedTTML = nil
            installedTTMLKey = ""
            installedTTMLShift = 0
            installedTrackKey = currentID.map(String.init)
            installedDuration = duration
            installedVerbatim = SettingsManager.shared.verbatimLyrics
            installedTranslation = SettingsManager.shared.showLyricsTranslation
            lyricsView.clear(time: 0, playing: false)
            lyricsView.setNeedsLayout()
            return
        }
        let verbatim = SettingsManager.shared.verbatimLyrics
        let translation = SettingsManager.shared.showLyricsTranslation
        let rawTTMLKey = Self.ttmlKey(ttml)
        // 时间里有 NaN/inf/超大值的 TTML 宁可不用：渲染器布局会把它转
        // Int，直接崩在歌词页。丢掉它，退回平台解析出来的那份。
        let validTTML: TTMLPresentation? = ttml.flatMap {
            Self.isRenderable($0.document) ? $0 : nil
        }

        // 文档是不是真的换了（不是显示选项变，而是歌词本体变了）。
        let rendererEmpty = lyricsView.document?.groups.isEmpty != false
        let hasLyrics = lyrics?.isEmpty == false || validTTML != nil
        // 换歌一律强制重装：上一首的文档即使内容碰巧相同，时间轴也属于
        // 另一首歌，必须按新歌的目标进度重新定位。
        let trackKey = currentID.map(String.init) ?? ""
        let trackChanged = trackKey != installedTrackKey
        guard (rendererEmpty && hasLyrics)
            || trackChanged
            || lyrics != installedLyrics
            || rawTTMLKey != installedTTMLKey
            || abs(duration - installedDuration) > 0.5
            || verbatim != installedVerbatim
            || translation != installedTranslation
        else { return }

        // 切歌会先把歌词清成 nil，然后新歌词才到；那一刻 AVPlayer 往往
        // 还没换 item，livePlaybackTime 仍是上一首的位置——照它装载会把
        // 新歌词装到旧时间轴上（看起来像上一首没走）。
        let wasEmpty = installedLyrics == nil
        installedLyrics = lyrics
        installedTTML = validTTML
        installedTTMLKey = rawTTMLKey
        installedTTMLShift = validTTML?.shift ?? 0
        installedDuration = duration
        installedVerbatim = verbatim
        installedTranslation = translation
        installedTrackKey = trackKey

        // 文档时间 = 媒体时间 + 偏移。平台逐字歌词的偏移恒为 0。
        // NaN/inf 一律归零，渲染器内部把 Double 转 Int 时会直接 trap。
        let ttmlShift = validTTML?.shift ?? 0
        let fresh = trackChanged || wasEmpty
        let base: TimeInterval = fresh
            ? PlayerService.shared.progress
            : PlayerService.shared.livePlaybackTime
        let rawTime = base + ttmlShift
        let time = rawTime.isFinite ? max(0, rawTime) : 0
        let playing = PlayerService.shared.isAudiblyPlaying

        let ttml = validTTML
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

        // 交给渲染器之前消毒：丢掉时间非法/超大值的行，夹进可渲染区间。
        // 渲染器会把行高、像素宽高从 Double 转 Int，NaN/inf/1e300 都会 trap。
        guard let safe = Self.sanitized(document, fallbackDuration: duration) else {
            lyricsView.clear(time: time, playing: playing)
            lyricsView.setNeedsLayout()
            return
        }

        // 行数多的时候切到降级档（模糊半径更小、预渲染范围更窄、
        // 缓存更大），否则切歌时第一波模糊烘焙就会把主线程顶满。
        let heavy = safe.groups.count > 60
        if heavy != heavyDocument {
            heavyDocument = heavy
            lyricsView.configuration = configuration(lineTimingOnly: lineTimingOnly)
        }

        // 不再先 clear：install 内部会拆掉旧图层、清缓存并重建，和 MeloX 一致。
        lyricsView.install(
            document: safe,
            time: time,
            playing: playing
        )
        lastSyncTime = time
        lastSyncPlaying = playing
        // 暂停时帧循环不推进，装完主动画一帧，否则屏幕上还是空的。
        if !playing, !lyricsView.bounds.isEmpty {
            _ = lyricsView.synchronize(
                time: time, playing: false, seek: true, motion: .immediate)
            _ = lyricsView.render(at: CACurrentMediaTime())
        }
    }

    /// 歌词视图进入 window：补一次跳转同步 + 渲染。
    ///
    /// 「切歌没歌词、滑到评论区再滑回来才有」就是这条路径漏了：分页器
    /// 转场/被盖住时 install 装进去了却没画，滑回来那次布局才把它画出来。
    func hostDidAppear() {
        guard lyricsView.window != nil else { return }
        let size = lyricsView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        guard lyricsView.document?.groups.isEmpty == false else { return }
        hostSize = size
        lyricsView.refreshLayout()
        _ = lyricsView.synchronize(
            time: lastSyncTime, playing: lastSyncPlaying, seek: true, motion: .immediate)
        _ = lyricsView.render(at: CACurrentMediaTime())
    }

    /// 视图尺寸变化（分页器落位、控制栏收放）：重排并补一帧，不改滚动位置。
    func hostLayoutChanged() {
        guard lyricsView.window != nil else { return }
        let size = lyricsView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        guard lyricsView.document?.groups.isEmpty == false else { return }
        guard size != hostSize else { return }
        hostSize = size
        lyricsView.refreshLayout()
        _ = lyricsView.render(at: CACurrentMediaTime())
    }

    /// 歌词页/歌词窗是否在前台。对齐 MeloX 的 active：
    /// 不可见时不跑帧循环；重新可见时补一次跳转同步并画一帧。
    func setActive(_ active: Bool) {
        let becameVisible = active && !lyricsView.automaticDisplayUpdates
        lyricsView.automaticDisplayUpdates = active
        isActive = active
        guard active, becameVisible else { return }
        _ = lyricsView.synchronize(
            time: lastSyncTime, playing: lastSyncPlaying,
            seek: true, motion: .immediate)
        if !lyricsView.bounds.isEmpty {
            _ = lyricsView.render(at: CACurrentMediaTime())
        }
    }

    /// TTML 的轻量指纹：心跳里判断「是不是换了一份文档」，不做深比较。
    private static func ttmlKey(_ presentation: TTMLPresentation?) -> String {
        guard let presentation else { return "" }
        let document = presentation.document
        let first = document.groups.first?.main.range.start ?? -1
        let last = document.groups.last?.main.range.end ?? -1
        return "\(document.groups.count)|\(presentation.shift)|\(first)|\(last)"
    }

    /// 文档能不能安全交给渲染器：所有主行、词范围都是有限值，时长合理。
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
    /// 这一块歌词是否在前台可见。对齐 MeloX 的 active：不可见时不跑帧循环，
    /// 重新可见时补一次跳转同步并画一帧——「切到别的页再回来」不会再空着。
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
                model.bind(player: player)
                model.setActive(active)
                model.reload(
                    player.lyrics, ttml: player.lyricTTML, duration: player.duration)
            }
            .onDisappear {
                // 页面转场期间停掉帧循环，回来时 setActive 会补一次同步。
                model.setActive(false)
            }
            // 不在 onDisappear 里 unbind：TabView 切到评论页也会触发它，
            // 而回程的 onAppear 可能先到。订阅和心跳保留，页面真正销毁时
            // model 释放、sink 自动取消，心跳也会在下一拍自行停掉。
            .onReceive(player.$currentTrack) { _ in
                // 直接按播放器当前这份词重装；没有 clear，install 会替换旧文档。
                model.reload(
                    player.lyrics, ttml: player.lyricTTML,
                    duration: player.duration)
            }
            .onChange(of: active) { value in
                model.setActive(value)
                if value {
                    model.reload(
                        player.lyrics, ttml: player.lyricTTML, duration: player.duration)
                }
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
