#if os(iOS)
import Combine
import AVFoundation
import Foundation
import OSLog
import MelismaKit

enum RepeatMode: String, CaseIterable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Where the current queue came from — used for scrobbling and UI affordances.
enum PlaySource: Codable, Equatable {
    case playlist(Int)
    case album(Int)
    case artist(Int)
    case daily
    case cloud
    case none

    var sourceID: Int {
        switch self {
        case .playlist(let id), .album(let id), .artist(let id): return id
        default: return 0
        }
    }
}

/// Where playback started from — listed under "Recently Played" in the Dock
/// menu, where picking one reloads it and starts playing again.
///
/// This is deliberately separate from `PlaySource`: heartbeat mode plays out
/// of the liked-songs playlist for scrobbling purposes, but as a *place* it is
/// its own thing, and the recents page has no source at all.
struct PlayContext: Codable, Hashable {
    enum Kind: String, Codable {
        /// Reloaded by id.
        case playlist, album, artist
        /// Fixed per-account entry points, each reloaded from its own API.
        case daily, cloud, recents, heartbeat, fm
    }

    let kind: Kind
    /// Zero for the fixed entry points, which have no id of their own.
    let id: Int
    let name: String

    static func playlist(id: Int, name: String) -> PlayContext {
        .init(kind: .playlist, id: id, name: name)
    }

    static func album(id: Int, name: String) -> PlayContext {
        .init(kind: .album, id: id, name: name)
    }

    static func artist(id: Int, name: String) -> PlayContext {
        .init(kind: .artist, id: id, name: name)
    }

    static var daily: PlayContext { .init(kind: .daily, id: 0, name: String(localized: "每日推荐")) }
    static var cloud: PlayContext { .init(kind: .cloud, id: 0, name: String(localized: "音乐云盘")) }
    static var recents: PlayContext { .init(kind: .recents, id: 0, name: String(localized: "最近播放")) }
    static var heartbeat: PlayContext { .init(kind: .heartbeat, id: 0, name: String(localized: "心动模式")) }
    static var fm: PlayContext { .init(kind: .fm, id: 0, name: String(localized: "私人漫游")) }

    /// Identity is the place, not its current title — a renamed playlist is
    /// still the same entry in the recents list.
    static func == (lhs: PlayContext, rhs: PlayContext) -> Bool {
        lhs.kind == rhs.kind && lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(id)
    }
}

enum RightPanel {
    case lyrics, queue
}

/// The playback engine: queue, shuffle/repeat, personal FM, URL resolution,
/// lyrics, scrobbling. Modeled on YesPlayMusic's Player class, backed by AVPlayer.
/// High-frequency playback position, isolated so per-tick updates only
/// re-render the scrubbers/lyrics that observe it — not every view holding
/// the PlayerService.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var progress: TimeInterval = 0
}

/// Which lyric line is current.
///
/// Every lyric view used to derive this itself, which meant observing the clock
/// and re-rendering on every tick just to discover the line hadn't changed —
/// and for the now-playing page, whose body is the whole immersive layout, that
/// was five full re-evaluations a second. Computing it once here and publishing
/// only on a change turns that into one re-render per lyric line.
@MainActor
final class LyricsCursor: ObservableObject {
    @Published var activeIndex: Int?
}

/// 一份可渲染的 TTML 歌词。
///
/// 和 `lyrics` 分开发布：平台逐字先上屏，TTML 是**同一首歌内的二次升级**。
/// 两者绑在一个值里，避免 `document` 与 `shift` 分两次 `@Published`
/// 触发两次重装——`@Published` 是 willSet 语义，分开订阅会读到半新半旧的状态。
struct TTMLPresentation: Equatable {
    let document: LyricsDocument
    /// 文档时间相对播放时间的偏移（秒）。TTML 与基准整体差一个前奏时，
    /// 渲染时钟要加上它，逐字、翻译、伴唱才会一起对齐。
    let shift: TimeInterval
}

@MainActor
final class PlayerService: ObservableObject {
    static let shared = PlayerService()

    // MARK: - Observable state

    @Published private(set) var queue: [Track] = []
    @Published private(set) var shuffledQueue: [Track] = []
    @Published private(set) var playNextList: [Track] = []
    @Published private(set) var currentIndex = -1
    @Published private(set) var currentTrack: Track?
    private var playbackAccountID: Int?
    @Published private(set) var source: PlaySource = .none
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var servedQuality: String?
    @Published private(set) var unblockSource: String?
    @Published private(set) var isTrial = false
    /// 智能混音正在做接歌淡入：进度条据此发亮。
    @Published private(set) var autoMixTransitioning = false
    let clock = PlaybackClock()
    let lyricsCursor = LyricsCursor()
    let sleepTimer = SleepTimer()
    /// Passthrough to the clock so existing `progress` reads/writes keep working.
    var progress: TimeInterval {
        get { clock.progress }
        set { clock.progress = newValue }
    }
    @Published var repeatMode: RepeatMode = .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat") }
    }

    @Published private(set) var shuffleEnabled = false
    @Published var volume: Float = 1 {
        didSet {
            engine.volume = volume
            autoMixBackend?.volume = volume
            UserDefaults.standard.set(volume, forKey: "player.volume")
        }
    }

    @Published private(set) var isFMMode = false
    @Published private(set) var fmUpcoming: [Track] = []
    /// Where playback was most recently started from, newest first —
    /// surfaced as "Recently Played" in the Dock menu.
    @Published private(set) var recentContexts: [PlayContext] = []
    @Published private(set) var lyrics: ParsedLyrics?
    /// 当前 `lyrics` 属于哪首歌。切歌瞬间 currentTrack 已换成新歌而
    /// lyrics 还是旧值（或 nil）——歌词渲染层靠这个字段判断「这份歌词
    /// 到底能不能装」，任何异步时序交错下都不会再把上一首的歌词装上去。
    @Published private(set) var lyricsTrackID: Int?
    /// 歌词加载阶段：播放页据此在「加载中」和「暂无歌词」之间分流。
    @Published private(set) var lyricsPhase: LyricsLoadPhase = .idle
    /// 当前歌词来自哪个平台、是不是逐字，歌词页角标和播放信息读它。
    @Published private(set) var lyricOrigin: LyricOrigin?
    /// 在线 TTML 升级结果。nil 表示继续用 `lyrics` 里那份平台逐字；
    /// 非 nil 时歌词页改渲染 TTML（对唱、伴唱、ruby 都在这份文档里）。
    @Published private(set) var lyricTTML: TTMLPresentation?
    /// 当前这轮 TTML 升级任务。换歌或重新发布歌词时取消，旧结果不得覆盖新歌。
    private var ttmlTask: Task<Void, Never>?
    @Published var activePanel: RightPanel?
    @Published var showNowPlaying = false

    /// The list the player is walking through (shuffled or ordered).
    var activeQueue: [Track] { shuffleEnabled ? shuffledQueue : queue }

    var upcomingTracks: [Track] {
        guard !activeQueue.isEmpty, currentIndex >= 0 else { return playNextList }
        let rest = activeQueue.suffix(from: min(currentIndex + 1, activeQueue.count))
        return playNextList + Array(rest.prefix(200))
    }

    var hasCurrentTrack: Bool { currentTrack != nil }

    // MARK: - Engine

    private let engine = AVPlayer()
    private var lastPlaybackCheckpoint = ContinuousClock.now

    // MARK: AutoMix 双 deck 引擎（上游 0.4.x iOS 移植）
    /// 开着智能混音时由它接管播放；关掉就完全回到 AVPlayer。
    private var autoMixBackend: AutoMixPlaybackBackend?
    private var autoMixObservations: Set<AnyCancellable> = []
    private var autoMixRemoteURL: URL?
    private var autoMixDurationMS: Int?
    private var retiringCacheLease: UUID?
    private var retiringOfflineLease: OfflinePlaybackLease?
    private var usesAutoMixEngine = false
    /// 播放启动后盯着「是否真的出声」。见 `armStallWatchdog`。
    private var stallWatchdog: Task<Void, Never>?

    /// Live playback position straight from the player, for smooth per-frame
    /// karaoke highlighting (the published `progress` is intentionally coarse).
    var livePlaybackTime: TimeInterval {
        if usesAutoMixEngine {
            // 交接瞬间后端可能短暂 isLoaded=false；此时退回 AVPlayer 的时钟，
            // 不要退回 0.2 秒粗采样的 progress——那会让歌词整首停住。
            if let t = autoMixBackend?.position {
                // 双 deck 引擎报的是「已经渲染」的位置，比耳朵听到的声音
                // 提前一个延迟：deck 效果链 + 主链 + 输出呈现（蓝牙耳机
                // 尤其明显，0.2 秒以上）。歌词读这个时钟，必须把整段延迟
                // 扣掉，否则字跑在人声前。引擎读不到自己的链路延迟时才退回
                // 会话层估算。
                let lead = autoMixBackend?.audibleLead ?? 0
                let fallback = lead > 0 ? lead : Self.audioOutputLatency
                return max(0, t - fallback)
            }
            let t = engine.currentTime().seconds
            return t.isFinite ? t : progress
        }
        let t = engine.currentTime().seconds
        return t.isFinite ? t : progress
    }

    /// 当前音频路由的输出延迟（含 IO 缓冲）。引擎时钟比 audible 早这么多。
    private static var audioOutputLatency: TimeInterval {
        let session = AVAudioSession.sharedInstance()
        let output = session.outputLatency.isFinite ? session.outputLatency : 0
        let io = session.ioBufferDuration.isFinite ? session.ioBufferDuration : 0
        return max(0, output + io)
    }

    /// 当前是否由双 deck 混音引擎出声。歌词层要据此选择时间源：
    /// 混音引擎的位置要从音频队列同步取，心跳里每拍读它会卡主线程。
    var isAutoMixEngaged: Bool { usesAutoMixEngine }

    /// 时钟诊断用：引擎原始位置、呈现延迟、当前是文件还是流、哪一路 deck。
    var autoMixDebugSnapshot: (raw: TimeInterval, lead: TimeInterval, isFile: Bool, deck: String)? {
        guard usesAutoMixEngine, let backend = autoMixBackend, let raw = backend.position else {
            return nil
        }
        return (raw, backend.audibleLead, backend.hasLocalFile, String(describing: backend.activeDeck))
    }

    /// 真的在出声，而不只是「用户按了播放」。
    ///
    /// `isPlaying` 是意图：点播放就置 true，哪怕音频流还卡在
    /// `.waitingToPlayAtSpecifiedRate`。歌词、频谱这类跟着媒体时间走的东西
    /// 必须看 `timeControlStatus`——否则网络卡住时，画面会按墙钟自己往前跑，
    /// 看起来就是「歌词在逐字，歌却没响」。
    var isAudiblyPlaying: Bool {
        if usesAutoMixEngine { return isPlaying && !isBuffering }
        return isPlaying && engine.timeControlStatus == .playing
    }
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var audioResourceLoader: CachingAudioResourceLoader?
    private var pendingAudioResourceLoader: CachingAudioResourceLoader?
    private var audioCacheLease: UUID?
    private var statusObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var resolveGeneration = 0
    /// 这首歌已经因为「地址打不开」降过几次档。
    /// 对齐 LX-Y 的 lowerQuality 策略：从当前档位一路往下试，试到
    /// 128k 才换源；上限 4 次覆盖 flac→320k→192k→128k 全阶梯。
    private var lowerQualityAttempts = 0
    /// 失败策略里的 playNext 是否已经用过（每首歌一次）。
    private var didAutoAdvanceOnFailure = false
    /// 取链失败后是否已经做过 2–6 秒的延迟重试（每首歌一次）。
    private var didDelayRetry = false
    /// （已移除）30 秒无声自动切歌任务。音频卡住时不再跳歌。
    /// 当前这一首的解析任务。切歌时必须取消：每次 `startPlaying` 都会新建
    /// 一个任务，旧任务只靠 generation 判断自己是否过期——判断发生在每个
    /// await 之后，而 LX 脚本解析一次要串行跑两轮脚本 × 若干音质档，中间
    /// 那些请求不会自己停。连着切四首就是四份解析同时在跑，共享的 JS
    /// 引擎把它们排队，新歌反而排在最后，界面卡在 0:00 不动。
    private var resolveTask: Task<Void, Never>?
    /// 歌词解析任务。切歌和重试都要能把上一次取消掉，否则旧歌的结果
    /// 晚一步回来，会盖掉新歌的歌词。
    private var lyricsTask: Task<Void, Never>?
    /// 提前解析好的下一首歌词。播放满 7 秒后后台解析，自动混音交接
    /// 那一刻直接上屏，不用再等平台匹配的几秒。
    private var preloadedLyrics: [Int: ResolvedLyric] = [:]
    private var lyricPreloadTask: Task<Void, Never>?
    /// 当前曲目的重拍时间轴，供播放页「重拍暗角」使用。
    @Published private(set) var beatGrid: [TimeInterval] = []
    private var consecutiveFailures = 0
    /// Why the last playback URL request failed, when it failed in transit
    /// or the service refused it, rather than answering with no URL. Named
    /// in the 无法播放 toast, as on macOS (#209).
    /// 诊断面板要读，所以只放开读权限。
    private(set) var lastResolveFailure: String?
    /// The code the service answered with when it gave no URL, named only
    /// when the song itself shows no reason it can't be played.
    private var lastRefusalCode: Int?
    private static let resolveLog = Logger(subsystem: "sb.moe.kumone", category: "playback")
    private var attemptedUnblockSources: Set<AudioSourceID> = []
    private var currentUnblockSourceID: AudioSourceID?
    /// 当前这一条音频流是哪个 LX 脚本给的。流打不开时要靠它把脚本排除掉，
    /// 才能换到下一个音源，而不是反复要同一个放不出来的地址。
    private var lxScriptForCurrentItem: String?
    /// 本次播放里已经证明「给的地址放不出来」的脚本。
    private var lxFailedScriptIDs: Set<String> = []
    /// LX 全失败后已经回过一次官方，避免官方也失败时来回打转。
    /// The resolve generation that already spent its one reload after a
    /// failed item, so a reload that fails too gives up instead of looping.
    private var itemRetryGeneration: Int?
    /// Set when a failure skips to the next song, so that skip keeps counting
    /// toward the stop after five in a row instead of resetting it.
    private var scrobbled = false
    private var startScrobbled = false

    // MARK: - Offline playback (downloads)

    /// The song that could not play because it is not on this device.
    @Published var offlineIssue: OfflinePlaybackIssue?
    /// Held while the player item reads a downloaded file, so the download
    /// cannot be deleted from under it.
    private var offlinePlaybackLease: OfflinePlaybackLease?
    private var offlineScan: Task<Void, Never>?
    private var offlineScanID = UUID()
    private var networkState = DownloadNetworkState.unknown
    private var networkObservation: AnyCancellable?
    private var offlineActivatedScope: String?
    /// Set by an automatic advance and consumed by `startPlaying`: a song that
    /// turns out to be missing offline is skipped rather than reported.
    private var pendingAutoAdvance = false
    private var currentWasAdvanced = false

    // MARK: - Queue prefetch (song cache)

    /// Fills the cache with the next few songs while the network is free.
    private let queuePrefetcher = QueuePrefetcher()
    private var prefetchObservations: Set<AnyCancellable> = []
    private var prefetchUpdateScheduled = false
    /// 当前这首歌的预加载计时器是否已经装上。
    private var preloadArmTrackID: Int?
    private var preloadTask: Task<Void, Never>?
    private var preloadedLyricTrackID: Int?

    /// 预解析好的下一首直链。只存 URL——不创建 item、不下载文件、不碰任何
    /// 播放状态（旧版播放器的做法）。切歌时直接命中，省掉一次脚本往返。
    private var preloadedURLs: [Int: PreloadedURL] = [:]
    private var preloadURLTask: Task<Void, Never>?
    /// 正在为当前这首歌解析。预加载看到它就让出，别和主播放抢同一个脚本。
    private var activeResolveCount = 0
    /// 直链有效期。签名通常几分钟，过期的直接丢掉。
    private let preloadURLTTL: TimeInterval = 300

    private struct PreloadedURL {
        let url: URL
        let timestamp: Date
        let scriptID: String
        let scriptName: String
        let quality: String
        /// 取流平台（wy/tx/kw…）。命中缓存时要据此恢复「第三方源」标记，
        /// 否则跨平台地址会被当成网易云官方地址展示。
        var platform: String = "wy"
    }

    private enum ResolvedURLLoadResult {
        case loaded
        case superseded
    }

    private init() {
        engine.actionAtItemEnd = .pause
        sleepTimer.onDeadlineReached = { [weak self] in
            self?.pause()
        }
        volume = UserDefaults.standard.object(forKey: "player.volume") as? Float ?? 0.8
        engine.volume = volume
        repeatMode = UserDefaults.standard.string(forKey: "player.repeat")
            .flatMap(RepeatMode.init) ?? .off
        usesAutoMixEngine = SettingsManager.shared.automixEnabled
        observeAutoMixSettings()

        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Failed to activate audio session: \(error)")
        }

        // Resume after interruptions (phone calls, WeChat voice messages, …).
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.handleAudioInterruption(note)
            }
        }
        // Pause when the output route disappears (headphones unplugged).
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
                      reason == .oldDeviceUnavailable, self.isPlaying else { return }
                self.pause()
            }
        }
        #endif

        timeObserver = engine.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing, !self.usesAutoMixEngine else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }

                // seek 落定窗口内的脏样本直接丢：离目标太远的采样要么是
                // seek 前的旧位置，要么是 AVPlayer 报出的条目时长。
                // 向后只要落后目标 0.35 秒就不能放行——歌词的外推时钟
                // 会把它当成一次真正的回拨，整句逐字重新扫一遍。
                // duration(to:) 是 InstantProtocol 的必需成员，比运算符
                // 重载可靠。
                if self.lastSeekAt.duration(to: .now) < .seconds(1.2) {
                    if seconds < self.lastSeekTarget - 0.35 { return }
                    if abs(seconds - self.lastSeekTarget) > 1.5 { return }
                }

                // Lyrics need this cadence to stay in sync; the cursor itself
                // only publishes when the line actually changes.
                self.updateLyricsCursor(at: seconds)

                // The scrubber does not. Publishing the position every tick
                // re-renders it — and SwiftUI rebuilds the display list for the
                // whole tree each time — to move the thumb a fraction of a
                // pixel. Half a second is still smoother than the eye needs.
                if abs(seconds - self.progress) > 0.45 {
                    self.progress = seconds
                    NowPlayingManager.shared.updateElapsed(seconds, rate: self.isPlaying ? 1 : 0)
                }
                if self.isPlaying, self.lastPlaybackCheckpoint.duration(to: .now) >= .seconds(20) {
                    self.persistState()
                }
            }
        }

        statusObservation = engine.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                self?.isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }

        NowPlayingManager.shared.attach(to: self, avPlayer: engine)
        offlineActivatedScope = AccountStore.shared.offlineScope
        networkObservation = DownloadManager.shared.$network.removeDuplicates().sink { [weak self] network in
            self?.networkState = network
        }
        observePrefetchInputs()
        // The cache keeps its default limit until something writes to it, and
        // trims to that on every release; a cache-only session must not lose
        // songs on the way.
        if SettingsManager.shared.enableAudioCache {
            Task { try? await AudioCache.shared.enforce(maximumSizeMB: await SettingsManager.shared.effectiveAudioCacheSizeMB()) }
        }
        restoreState()
    }

    /// Set while the user drags the seek bar so the time observer doesn't fight the thumb.
    var isScrubbing = false
    /// 最近一次 seek 的目标位置与时刻。
    ///
    /// AVPlayer 在 seek 落定前的采样不可信：可能报出 seek 前的旧位置，
    /// 甚至把条目时长当成当前时间——进度条会先跳满再弹回，歌词游标也
    /// 会跟着乱跳一帧。落定窗口（1.2 秒）内的采样若离目标超过 1.5 秒，
    /// 一律丢弃。
    private var lastSeekTarget: TimeInterval = 0
    private var lastSeekAt = ContinuousClock.now
    /// 自动混音交接的时刻。双 deck 交换的头一两秒，引擎可能还在报
    /// 上一首的播放位置；这个窗口里超过新曲时长的采样一律丢掉，
    /// 否则进度条会先跳到结尾，新歌歌词也会跟着定位到最后一句。
    private var lastAutoMixHandoverAt: ContinuousClock.Instant?

    #if os(iOS)
    private var wasPlayingBeforeInterruption = false

    private func handleAudioInterruption(_ note: Notification) {
        guard let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                // The system already silenced us; sync our state and UI.
                isPlaying = false
                NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                persistState()
            }
        case .ended:
            let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            guard wasPlayingBeforeInterruption, options.contains(.shouldResume) else { return }
            wasPlayingBeforeInterruption = false
            try? AVAudioSession.sharedInstance().setActive(true)
            engine.play()
            isPlaying = true
            NowPlayingManager.shared.updateElapsed(progress, rate: 1)
        @unknown default:
            break
        }
    }
    #endif

    // MARK: - Entry points

    /// - Parameter context: the place these tracks came from. Supplying it
    ///   lists that place in the Dock menu's recently played section; callers
    ///   playing an ad-hoc selection (search results, a single track) omit it.
    func play(tracks: [Track], source: PlaySource, startAt track: Track? = nil,
              context: PlayContext? = nil) {
        guard !tracks.isEmpty else { return }
        if let context { recordRecent(context) }
        isFMMode = false
        queue = tracks
        self.source = source
        playNextList.removeAll()
        let startTrack = track ?? tracks[0]
        if shuffleEnabled {
            reshuffle(keeping: startTrack)
            currentIndex = 0
        } else {
            currentIndex = tracks.firstIndex(where: { $0.id == startTrack.id }) ?? 0
        }
        startPlaying(activeQueue[currentIndex])
    }

    func playTrack(_ track: Track) {
        if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
            startPlaying(track)
        } else {
            play(tracks: [track], source: .none)
        }
    }

    /// Insert a track right after the current one.
    func addToPlayNext(_ track: Track, playNow: Bool = false) {
        playNextList.append(track)
        if playNow || currentTrack == nil {
            advanceToNext(userInitiated: true)
        } else {
            ToastCenter.shared.show(String(localized: "已添加到下一首播放"))
        }
    }

    func togglePlayPause() {
        guard let track = currentTrack else { return }
        if isPlaying {
            pause()
            return
        } else if usesAutoMixEngine {
            // 智能混音走双 deck：`engine.currentItem` 永远是 nil，先判断它
            // 就会走成「重新起播」，点播放没反应、点暂停也停不下来。
            autoMixBackend?.resume(from: livePlaybackTime)
            isPlaying = true
            isBuffering = false
        } else if engine.currentItem == nil {
            // Restored session: re-resolve the source.
            startPlaying(track, resumeAt: progress)
            return
        } else {
            engine.play()
            isPlaying = true
            armStallWatchdog(generation: resolveGeneration)
            scrobbleStartIfNeeded()
        }
        NowPlayingManager.shared.updateElapsed(progress, rate: isPlaying ? 1 : 0)
    }

    func pause() {
        stallWatchdog?.cancel()
        stallWatchdog = nil
        if usesAutoMixEngine { autoMixBackend?.pause() }
        engine.pause()
        isPlaying = false
        AudioSpectrum.shared.reset()
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        persistState()
    }

    func next() {
        advanceToNext(userInitiated: true)
    }

    func previous() {
        if isFMMode { return }
        if progress > 4 || activeQueue.isEmpty {
            seek(to: 0)
            return
        }
        var idx = currentIndex - 1
        if idx < 0 {
            guard repeatMode == .all else {
                seek(to: 0)
                return
            }
            idx = activeQueue.count - 1
        }
        currentIndex = idx
        startPlaying(activeQueue[idx])
    }

    /// Recomputes the current lyric line, publishing only on a change.
    /// The lead makes a line light up just before it is sung.
    private func updateLyricsCursor(at seconds: TimeInterval) {
        let index = lyrics?.activeIndex(at: seconds + 0.2)
        if index != lyricsCursor.activeIndex {
            lyricsCursor.activeIndex = index
        }
    }

    func seek(to seconds: TimeInterval, completion: (@MainActor () -> Void)? = nil) {
        progress = seconds
        lastSeekTarget = seconds
        lastSeekAt = ContinuousClock.now
        updateLyricsCursor(at: seconds)
        if usesAutoMixEngine {
            autoMixBackend?.seek(to: seconds)
            if let completion { Task { @MainActor in completion() } }
        } else {
            engine.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                guard let completion else { return }
                Task { @MainActor in completion() }
            }
        }
        NowPlayingManager.shared.updateElapsed(seconds, rate: isPlaying ? 1 : 0)
        persistState()
    }

    func toggleShuffle() {
        guard !isFMMode else { return }
        shuffleEnabled.toggle()
        guard let current = currentTrack else { return }
        if shuffleEnabled {
            reshuffle(keeping: current)
            currentIndex = 0
        } else {
            currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? 0
        }
    }

    func cycleRepeatMode() {
        guard !isFMMode else { return }
        repeatMode = repeatMode.next
    }

    /// Single-button mode cycle for the iOS minimal transport row:
    /// sequential → loop all → loop one → shuffle → sequential.
    func cyclePlaybackMode() {
        guard !isFMMode else { return }
        if shuffleEnabled {
            toggleShuffle()
            repeatMode = .off
        } else {
            switch repeatMode {
            case .off:
                repeatMode = .all
            case .all:
                repeatMode = .one
            case .one:
                repeatMode = .off
                toggleShuffle()
            }
        }
    }

    /// Jump to a track in the upcoming list (queue panel click).
    func jumpTo(_ track: Track) {
        if let nextIdx = playNextList.firstIndex(where: { $0.id == track.id }) {
            playNextList.removeSubrange(0...nextIdx)
            startPlaying(track)
            return
        }
        if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
            startPlaying(track)
        }
    }

    func removeFromUpcoming(_ track: Track) {
        if let idx = playNextList.firstIndex(where: { $0.id == track.id }) {
            playNextList.remove(at: idx)
            return
        }
        if let idx = queue.firstIndex(where: { $0.id == track.id }), idx != currentIndex || shuffleEnabled {
            queue.remove(at: idx)
        }
        if let idx = shuffledQueue.firstIndex(where: { $0.id == track.id }) {
            shuffledQueue.remove(at: idx)
        }
    }

    /// Queue rows carry their occurrence, so a repeated song selects the row
    /// the listener clicked rather than its first occurrence.
    func jumpToUpcoming(at index: Int, matching trackID: Int) {
        guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
        switch selected.origin {
        case .inserted(let offset):
            playNextList.removeSubrange(0...offset)
        case .queue(let offset):
            if !playNextList.isEmpty { playNextList.removeAll() }
            currentIndex = offset
        case .fm: return
        }
        startPlaying(selected.track)
    }

    /// Removes the row itself: a repeated song leaves the occurrence the
    /// listener chose, not its first one, so the current index stays put.
    func removeUpcoming(at index: Int, matching trackID: Int) {
        guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
        switch selected.origin {
        case .inserted(let offset): playNextList.remove(at: offset)
        case .queue(let offset): removeQueueRow(at: offset, trackID: selected.track.id)
        case .fm: return
        }
    }

    /// The row sits after the current index in the active order; the other
    /// order drops one copy of the same song so both stay the same length.
    private func removeQueueRow(at offset: Int, trackID: Int) {
        if shuffleEnabled {
            shuffledQueue.remove(at: offset)
            if let idx = queue.firstIndex(where: { $0.id == trackID }) { queue.remove(at: idx) }
        } else {
            queue.remove(at: offset)
            if let idx = shuffledQueue.firstIndex(where: { $0.id == trackID }) { shuffledQueue.remove(at: idx) }
        }
    }

    /// 长按拖动重排「即将播放」。索引以 `upcomingTracks` 为准；
    /// 排在最前面的插播（`playNextList`）钉住不动，`destination` 用的是
    /// 插入位置语义（与 `onMove` 一致）。
    func moveUpcomingTracks(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !isFMMode else { return }
        let pinned = playNextList.count
        let moved = source.filter { $0 >= pinned }.map { $0 - pinned }.sorted()
        guard !moved.isEmpty else { return }
        let visible = Array(upcomingTracks.dropFirst(pinned))
        guard moved.allSatisfy({ $0 < visible.count }) else { return }
        let dropIndex = min(max(0, destination - pinned), visible.count)
        // 落点锚点：拖动前位于目标位置、又不在被拖动集合里的那一首。
        // 找不到（拖到末尾）就追加到队尾。
        var anchorID: Int?
        if dropIndex < visible.count {
            anchorID = visible.enumerated()
                .first(where: { $0.offset >= dropIndex && !moved.contains($0.offset) })?
                .element.id
        }
        let moving = moved.map { visible[$0] }
        // 正在播的那首之前的位置一律不能插：队列里同一首歌可能出现两次，
        // 按 id 找到的锚点未必在播放位之后，插错就会把 currentIndex 顶偏。
        let floor = currentIndex + 1
        if shuffleEnabled {
            Self.reorder(&shuffledQueue, moving: moving, before: anchorID, notBefore: floor)
            Self.reorder(&queue, moving: moving, before: anchorID, notBefore: 0)
        } else {
            Self.reorder(&queue, moving: moving, before: anchorID, notBefore: floor)
            Self.reorder(&shuffledQueue, moving: moving, before: anchorID, notBefore: 0)
        }
    }

    /// 按 id 把 `moving` 整体搬到 `anchorID` 之前。两份顺序都改，
    /// 这样拖完立刻开关随机播放也不会退回旧顺序。
    private static func reorder(
        _ array: inout [Track], moving: [Track], before anchorID: Int?, notBefore floor: Int
    ) {
        let ids = Set(moving.map(\.id))
        guard array.contains(where: { ids.contains($0.id) }) else { return }
        let payload = array.filter { ids.contains($0.id) }
        array.removeAll { ids.contains($0.id) }
        if let anchorID, let index = array.firstIndex(where: { $0.id == anchorID }) {
            array.insert(contentsOf: payload, at: max(index, min(floor, array.count)))
        } else {
            array.append(contentsOf: payload)
        }
    }

    /// The row at `index` of `upcomingTracks`, if it still shows `trackID`.
    private func upcomingCandidate(at index: Int, matching trackID: Int) -> PlaybackQueueCandidate? {
        let candidates = PlaybackQueuePlan.next(queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                                                fm: [], isFM: false, repeatAll: false, limit: max(0, index + 1))
        guard candidates.indices.contains(index), candidates[index].track.id == trackID else { return nil }
        return candidates[index]
    }

    // MARK: - Personal FM

    func startFM() {
        guard !isFMMode || !isPlaying else { return }
        recordRecent(.fm)
        isFMMode = true
        shuffleEnabled = false
        repeatMode = .off
        queue = []
        shuffledQueue = []
        playNextList = []
        currentIndex = -1
        source = .none
        Task { await fmAdvance() }
    }

    func fmNext() {
        guard isFMMode else { return }
        Task { await fmAdvance() }
    }

    func fmTrash() {
        guard isFMMode, let track = currentTrack else { return }
        Task {
            await fmAdvance()
            try? await MusicAPI.fmTrash(id: track.id)
        }
    }

    private func fmAdvance() async {
        if usesOfflineQueue {
            advanceOffline()
            return
        }
        if fmUpcoming.isEmpty {
            for attempt in 0..<3 {
                if let tracks = try? await MusicAPI.personalFM(), !tracks.isEmpty {
                    fmUpcoming = tracks
                    break
                }
                if attempt == 2 {
                    ToastCenter.shared.show(String(localized: "获取私人漫游数据失败"))
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        guard !fmUpcoming.isEmpty else { return }
        let track = fmUpcoming.removeFirst()
        pendingAutoAdvance = true
        startPlaying(track)
        if fmUpcoming.count < 1 {
            if let more = try? await MusicAPI.personalFM() {
                fmUpcoming.append(contentsOf: more)
            }
        }
    }

    // MARK: - Advancing

    private func advanceToNext(userInitiated: Bool) {
        if usesOfflineQueue, !nextCandidates().isEmpty {
            pendingAutoAdvance = !userInitiated
            advanceOffline()
            return
        }
        if isFMMode {
            Task { await fmAdvance() }
            return
        }
        if !playNextList.isEmpty {
            let track = playNextList.removeFirst()
            pendingAutoAdvance = !userInitiated
            startPlaying(track)
            return
        }
        guard !activeQueue.isEmpty else { return }
        var idx = currentIndex + 1
        if idx >= activeQueue.count {
            guard repeatMode == .all else {
                if userInitiated {
                    ToastCenter.shared.show(String(localized: "已经是最后一首了"))
                } else {
                    isPlaying = false
                    NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                }
                return
            }
            idx = 0
        }
        currentIndex = idx
        pendingAutoAdvance = !userInitiated
        startPlaying(activeQueue[idx])
    }

    private func handleItemEnded() {
        scrobbleIfNeeded(completed: true)

        if sleepTimer.consumeEndOfCurrentTrack() {
            progress = duration
            updateLyricsCursor(at: duration)
            pause()
            engine.replaceCurrentItem(with: nil)
            releaseCurrentPlaybackResources()
            return
        }

        guard isPlaying else { return }

        if repeatMode == .one, !isFMMode {
            scrobbled = false
            seek(to: 0)
            engine.play()
            isPlaying = true
            return
        }
        advanceToNext(userInitiated: false)
    }

    // MARK: - Source resolution

    private func startPlaying(_ track: Track,
                              localLease: OfflinePlaybackLease? = nil, resumeAt: TimeInterval = 0) {
        offlineScan?.cancel()
        offlineScan = nil
        offlineScanID = UUID()
        offlineIssue = nil
        currentWasAdvanced = pendingAutoAdvance
        pendingAutoAdvance = false
        pendingAudioResourceLoader?.cancel()
        pendingAudioResourceLoader = nil
        scrobbleIfNeeded(completed: false)
        // Silence the outgoing song now rather than when the next one is
        // ready: resolving its URL can take seconds, and meanwhile the old
        // item would keep playing under the new song's title and lyrics.
        if engine.currentItem != nil {
            engine.replaceCurrentItem(with: nil)
            releaseCurrentPlaybackResources()
        }
        playbackAccountID = AccountStore.shared.profile?.userId
        progress = resumeAt
        duration = track.duration
        servedQuality = nil
        unblockSource = nil
        currentUnblockSourceID = nil
        lxScriptForCurrentItem = nil
        lxFailedScriptIDs.removeAll()
        attemptedUnblockSources.removeAll()
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        isTrial = false
        lyricsTrackID = nil
        lyrics = nil
        lyricsPhase = .loading
        lyricOrigin = nil
        lyricTTML = nil
        ttmlTask?.cancel()
        scrobbled = false
        startScrobbled = false
        // currentTrack 最后再发布。@Published 是同步派发的：先发它，歌词
        // 驱动会立刻读到「上一首的 lyrics + 上一首的 progress」，把旧歌词
        // 装到旧时间轴上；等新歌词到达时又因为 installedTrackKey 已经是
        // 新歌而被判成「没换歌」，位置就错着不动了——也就是「人声已经
        // 唱到第五句，逐字还停在前一句」。
        currentTrack = track
        PlaybackCacheCatalog.shared.note(track)
        isPlaying = true
        scheduleLyricPreload()
        // 不做「30 秒无声自动切歌」。音频卡住时留在原地：真正取到地址但
        // 打不开的情形已经由 handleItemFailure 的降档/换源策略兜住；剩下
        // 的纯缓冲卡顿切歌只会让用户永远停在没听过的歌上——表现就是
        // 「无法播放一直自动换歌」。
        // 一换歌就重置报告。以前这次重置写在 resolveAndLoad 开头，
        // 而 resolveAndLoad 在「过期任务」「直接播本地文件」等路径上会
        // 提前返回，报告就停在上一首——用户打开播放信息，看到的是上一首
        // 的音源，route 还是默认的「官方音源」。
        lowerQualityAttempts = 0
        didAutoAdvanceOnFailure = false
        didDelayRetry = false
        PlaybackDiagnostics.shared.begin(
            track: track, requestedQuality: SettingsManager.shared.audioQuality)
        lyricsCursor.activeIndex = nil
        // Before the URL is even resolved: holds the bars still rather than
        // letting them fall back to the decorative animation for the moment it
        // takes to find out whether this source can be tapped.
        AudioSpectrum.shared.beginPreparing()
        resolveGeneration += 1
        let generation = resolveGeneration
        consecutiveFailures = 0

        NowPlayingManager.shared.updateMetadata(for: track, duration: track.duration)
        persistState()

        resolveTask?.cancel()
        preloadURLTask?.cancel()
        resolveTask = Task { [weak self] in
            guard let self else { return }
            await self.resolveAndLoad(track, generation: generation, localLease: localLease, resumeAt: resumeAt)
        }
        lyricsTask?.cancel()
        lyricsTask = Task {
            await loadLyrics(for: track, generation: generation)
        }
    }

    /// - Parameter skipsLocalCopies: set when the downloaded or cached copy
    ///   just failed to play, so the reload fetches the song again instead
    ///   of the same file.
    private func resolveAndLoad(_ track: Track, generation: Int,
                                localLease: OfflinePlaybackLease? = nil,
                                skipsLocalCopies: Bool = false,
                                resumeAt: TimeInterval = 0,
                                qualityOverride: String? = nil) async {
        // 过期或已被取消的解析任务什么都不该改：下面的状态都是共享的，
        // 旧任务晚一步醒来会把新歌的失败原因、音质、诊断一起覆盖掉。
        guard !Task.isCancelled, generation == resolveGeneration else { return }
        activeResolveCount += 1
        defer { activeResolveCount -= 1 }
        let quality = qualityOverride ?? SettingsManager.shared.audioQuality.rawValue
        // 降档重试要把 LX 档位（320k）传给取链层；正常路径用用户偏好。
        let lxQualityOverride = qualityOverride.map { LxPlaybackService.lxQuality(from: $0) }
        // 云盘歌只走官方：那是用户自己上传的文件，脚本本来也拿不到，
        // 更不该在官方失败后去命中带「第三方源」标记的缓存。
        let allowsUnblock = SettingsManager.shared.canResolveUnblockedTracks
            && !track.isCloud && track.programID == nil
        // 播放链路完全不参与音频文件缓存（读也不读、写更不写）。
        //
        // 你只允许两种音频落盘：手动下载的歌（走 DownloadManager）和
        // 半截文件的断点续传。歌曲缓存的 Toggle 也不该出现在设置里——
        // 它带来的问题（半截文件、坏条目、清缓存才能修的卡死）远大于
        // 收益。离线副本的查询保留：那是下载文件的正规入口。
        let cacheEnabled = false
        lastResolveFailure = nil
        lastRefusalCode = nil

        // A downloaded copy beats the network, and is all there is without one.
        if !skipsLocalCopies, let lease = await offlineLeaseWithDeadline(
            for: track, generation: generation, reusing: localLease) {
            PlaybackDiagnostics.shared.localFile(
                trackID: track.id, route: .download, quality: quality, size: nil
            )
            await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
            return
        }
        guard generation == resolveGeneration else { return }

        // 播放缓存：上一次播放（流式镜像 / 智能混音预取）已经把整首落到
        // 本地，直接用它，不再重新取链。坏文件由「不读本地副本」的重试兜住。
        if !skipsLocalCopies,
           let cached = await EngineAudioCache.shared.cachedFile(trackID: track.id) {
            guard generation == resolveGeneration else { return }
            PlaybackDiagnostics.shared.localFile(
                trackID: track.id, route: .cache,
                quality: cached.level, size: Int(cached.size))
            await playCachedFile(cached.url, quality: cached.level,
                                 for: track, generation: generation, resumeAt: resumeAt)
            return
        }
        guard generation == resolveGeneration else { return }

        if cacheEnabled {
            do {
                // A copy from a third-party source is not played ahead of
                // the service: it was cached when the service once refused
                // the song, often for a moment, and would otherwise stand in
                // for it from then on. It is still played below, once the
                // service refuses again.
                if let cached = await cacheEntryWithDeadline(
                    for: track.id,
                    requestedQuality: quality,
                    allowsUnblock: false
                ) {
                    guard generation == resolveGeneration else { return }
                    let lease = await AudioCache.shared.retain(cached)
                    guard generation == resolveGeneration else {
                        releaseAudioCacheLease(lease)
                        return
                    }
                    servedQuality = cached.metadata.servedQuality
                    if case .unblock(let source) = cached.metadata.source {
                        unblockSource = source
                    }
                    PlaybackDiagnostics.shared.localFile(
                        trackID: track.id, route: .cache,
                        quality: cached.metadata.servedQuality, size: nil
                    )
                    _ = await installResolvedAsset(
                        Self.makeAsset(url: cached.fileURL, quality: cached.metadata.servedQuality),
                        for: track,
                        generation: generation,
                        durationMS: nil,
                        cacheLease: lease,
                        resumeAt: resumeAt
                    )
                    return
                }
            } catch {
                print("Audio cache lookup failed: \(error)")
            }
        }

        // Without a network, the cache is the last place to look.
        if usesOfflineQueue {
            if cacheEnabled, await loadFallbackCache(for: track, generation: generation, allowsUnblock: allowsUnblock, resumeAt: resumeAt) { return }
            guard generation == resolveGeneration else { return }
            unavailableOffline(track, generation: generation)
            return
        }

        // 除云盘外，所有歌曲都走 自定义音源。官方地址只留给云盘：
        // 云盘文件是用户自己上传的，不受版权限制，官方接口就能给。
        // 注意按「这首歌是不是云盘文件」判断，而不是看播放队列从哪进来——
        // 从歌单里点到一首云盘歌同样要留在官方。
        if AppleMusicCatalog.isAppleMusicTrackID(track.id) {
            await resolveAppleMusicTrack(track, generation: generation, resumeAt: resumeAt)
            return
        }

        if !track.isCloud, track.programID == nil {
            // 播客节目只走官方音源：LX 脚本按音乐搜不到，取链只会白等。
            // 上面几步都有 await（下载副本、缓存查询）。连点切歌时旧任务
            // 可能在这里醒来，它已经属于上一首，不能再去动当前状态。
            guard generation == resolveGeneration else { return }
            LxScriptStore.shared.load()
            guard LxPlaybackService.shared.hasEnabledScript else {
                lastResolveFailure = String(
                    localized: "没有启用的 自定义音源，请到「设置 → 播放 → 自定义音源」导入")
                PlaybackDiagnostics.shared.failed(
                    trackID: track.id, reason: lastResolveFailure ?? "")
                handleUnplayable(track)
                return
            }

            // 预解析命中：切歌时直接用存好的直链，省掉一次脚本往返。
            if let cached = preloadedURLs[track.id],
               Date().timeIntervalSince(cached.timestamp) < preloadURLTTL {
                preloadedURLs[track.id] = nil
                servedQuality = cached.quality
                isTrial = false
                lxScriptForCurrentItem = cached.scriptID
                // 和正常解析路径保持一致：只有跨平台取流才占用「第三方源」
                // 展示位。预解析时就把 platform 存下来了，不能一律写 nil。
                switch cached.platform {
                case "tx": unblockSource = "\(cached.scriptName) · QQ"
                case "kw", "kg": unblockSource = "\(cached.scriptName) · 酷狗"
                default: unblockSource = nil
                }
                PlaybackDiagnostics.shared.resolved(
                    trackID: track.id, route: .lx, script: cached.scriptName,
                    quality: cached.quality, degraded: nil, url: cached.url)
                let result = await loadResolvedURL(
                    track, url: cached.url, durationMS: nil,
                    generation: generation, resumeAt: resumeAt)
                if case .loaded = result { return }
                guard generation == resolveGeneration else { return }
                // 存下来的地址失效（签名过期 / CDN 换节点）：删掉这条缓存，
                // 继续走正常解析，别在同一首上反复用同一个死链。
                MusicURLCache.removeAll(forTrackID: track.id)
                lxFailedScriptIDs.insert(cached.scriptID)
            }

            var triedScripts = lxFailedScriptIDs
            // 换源次数对齐 LX-Y 的 `player.toggleSourceMaxRetry` 默认值 5。
            for _ in 0..<5 {
                guard let lx = await LxPlaybackService.shared.resolveURL(
                    for: track, excluding: triedScripts, quality: lxQualityOverride,
                    // 一旦进入失败策略（降过档 / 延迟重试过 / 已跳过下一首），
                    // 这一轮的每个候选地址都要先验证可播，对齐 LX-Y 的
                    // validateAudioUrl；首次取链不验，避免拖慢起播。
                    validates: qualityOverride != nil || lowerQualityAttempts > 0 || didDelayRetry
                ) else { break }
                guard generation == resolveGeneration else { return }

                servedQuality = lx.quality
                isTrial = false
                lxScriptForCurrentItem = lx.scriptID
                // 只有跨平台取流才占用「第三方源」这个展示位；正常走网易云
                // 脚本时留空，否则缓存会被标成 unblock，控制中心也会显示
                // 一个并不存在的第三方来源。
                switch lx.platform {
                case "tx": unblockSource = "\(lx.scriptName) · QQ"
                case "kw", "kg": unblockSource = "\(lx.scriptName) · 酷狗"
                default: unblockSource = nil
                }
                announceLxSwitch(lx)
                PlaybackDiagnostics.shared.resolved(
                    trackID: track.id, route: .lx, script: lx.scriptName,
                    quality: lx.quality, degraded: lx.degraded, url: lx.url
                )

                let result = await loadResolvedURL(
                    track,
                    url: lx.url,
                    durationMS: nil,
                    generation: generation,
                    resumeAt: resumeAt
                )
                if case .loaded = result { return }
                guard generation == resolveGeneration else { return }

                // 脚本给了地址但引擎打不开（403、格式不支持、直链过期）：
                // 把这个脚本排除掉，换下一个再要一次。以前这条链路是断的，
                // 失败只会整首下载再失败，然后直接跳到下一首。
                triedScripts.insert(lx.scriptID)
                lxFailedScriptIDs.insert(lx.scriptID)
                lastResolveFailure = String(
                    localized: "\(lx.scriptName) 给出的地址无法播放")
            }

            // 不回退官方。非云盘歌的官方地址只对会员开放，一旦回退，用户
            // 拿到的就是 30 秒试听或「VIP 歌曲」提示——而他明明导入了音源。
            // 取链期间可能已经切歌：旧任务失败不能把新歌停掉。
            guard generation == resolveGeneration else { return }
            lastResolveFailure = LxPlaybackService.shared.lastError ?? lastResolveFailure
                ?? String(localized: "所有音源均不可用")
            // 对齐 LX-Y 的 delayRetry：取链失败后随机等 2–6 秒再取一次。
            // 多数是脚本侧瞬时超时，隔几秒就能拿到。
            if !didDelayRetry {
                didDelayRetry = true
                let delay = Double.random(in: 2...6)
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: "LX", quality: "-",
                    error: String(localized: "取链失败，\(Int(delay)) 秒后重试"))
                try? await Task.sleep(for: .seconds(delay))
                guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
                return await resolveAndLoad(
                    track, generation: generation,
                    resumeAt: resumeAt, qualityOverride: qualityOverride)
            }
            PlaybackDiagnostics.shared.failed(
                trackID: track.id, reason: lastResolveFailure ?? "")
            handleUnplayable(track)
            return
        }

        var data: SongURLData?
        /// 偏好档位要不到地址、退到标准音质才成功。官方响应有时不带
        /// `level`，只靠 servedQuality 反推会显示「未知」也不提示降质，
        /// 这里显式记下来。
        var fellBackToStandard = false
        do {
            data = try await MusicAPI.songURLRetrying(ids: [track.id], level: quality).first
            if data?.url == nil, quality != AudioQuality.standard.rawValue {
                data = try await MusicAPI.songURLRetrying(ids: [track.id], level: AudioQuality.standard.rawValue).first
                // 云盘文件是用户自己上传的那一份，接口按 level 拒绝并不代表
                // 音质下降。这里如果照常标记，界面上会冒出一句「已降到 128K」，
                // 可放的明明还是原文件。
                fellBackToStandard = data?.url != nil && !track.isCloud
            }
        } catch {
            guard generation == resolveGeneration else { return }
            if !(error is CancellationError) {
                lastResolveFailure = error.localizedDescription
                Self.resolveLog.error("Playback URL for \(track.id) failed: \(String(describing: error))")
            }
            // A download covers a request that died on the network. Anything
            // else goes on below: a cached copy, then third-party sources.
            if ConnectivityFailure.matches(error) {
                if let lease = await acquireOfflineLease(for: track, generation: generation, anyQuality: true) {
                    await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
                    return
                }
                guard generation == resolveGeneration else { return }
                if usesOfflineQueue {
                    if cacheEnabled, await loadFallbackCache(for: track, generation: generation, allowsUnblock: allowsUnblock, resumeAt: resumeAt) { return }
                    guard generation == resolveGeneration else { return }
                    unavailableOffline(track, generation: generation)
                    return
                }
            }
        }
        guard generation == resolveGeneration else { return }

        var resolvedURL: URL?
        if let urlString = data?.url {
            resolvedURL = URL(string: urlString.replacingOccurrences(of: "http://", with: "https://"))
        } else if let code = data?.code, code != 200 {
            lastRefusalCode = code
        }

        // 只给试听：先问脚本要完整版。官方对非会员只放 30 秒，而用户
        // 导入脚本就是为了听完整首——不能拿试听当成功。
        if data?.freeTrialInfo != nil,
           await resolveFromLxFallback(track, generation: generation, resumeAt: resumeAt) {
            return
        }
        guard generation == resolveGeneration else { return }

        // The service refused, or offers only a trial: a copy already cached,
        // of the service's own at another quality or of a third-party source,
        // plays before third-party sources are asked again. Trials are never
        // cached, so a cached copy of a trial song is the whole song.
        if resolvedURL == nil || data?.freeTrialInfo != nil, cacheEnabled,
           await loadFallbackCache(for: track, generation: generation, allowsUnblock: allowsUnblock, resumeAt: resumeAt) {
            return
        }
        guard generation == resolveGeneration else { return }

        // The service refused — try third-party sources (unblock-style).
        if resolvedURL == nil || data?.freeTrialInfo != nil, allowsUnblock {
            if await resolveAndLoadUnblocked(track, generation: generation, resumeAt: resumeAt) { return }
        }
        guard generation == resolveGeneration else { return }

        // The cache was already searched above, before third-party sources.
        guard let url = resolvedURL else {
            // 官方不给地址时，最后再用脚本试一次。
            //
            // 这条路径本来只有云盘歌才会走到。但“云盘”是接口字段推出来的：
            // 有些接口给普通歌也带 `pc`，一旦标错，用户点播放就只看到
            // 「官方音源 · 未知音质」，然后整首播不出来——而他明明导入了
            // 五个音源。脚本能给地址就用脚本，别在这里判死。
            if await resolveFromLxFallback(track, generation: generation, resumeAt: resumeAt) {
                return
            }
            guard generation == resolveGeneration else { return }
            let refusal = lastRefusalCode.map { String(localized: "网易云未给出播放地址（\($0)）") }
            let reason = lastResolveFailure ?? refusal ?? String(localized: "官方接口没有给出播放地址")
            PlaybackDiagnostics.shared.failed(trackID: track.id, reason: reason)
            handleUnplayable(track)
            return
        }

        servedQuality = data?.level
            ?? PlaybackDiagnostics.Report.qualityKey(fromBitrate: data?.br)
            ?? (fellBackToStandard ? AudioQuality.standard.rawValue : nil)
        PlaybackDiagnostics.shared.resolved(
            trackID: track.id,
            route: track.isCloud ? .cloud : .official,
            quality: servedQuality,
            size: data?.size,
            bitrate: data?.br,
            format: data?.type,
            degraded: fellBackToStandard ? true : nil,
            url: url
        )
        // 官方接口没有给偏好档位、退到标准音质才拿到地址：这条以前只写进
        // 诊断面板，播放页上什么都不显示。切歌时音质悄悄变差，用户只会
        // 以为播放器坏了，所以在页头明说一次。
        if fellBackToStandard {
            ToastCenter.shared.show(
                String(localized: "该曲没有更高音质，已降到 \(Self.qualityText(AudioQuality.standard.rawValue))"))
        }
        if data?.freeTrialInfo != nil {
            isTrial = true
            ToastCenter.shared.show(String(localized: "VIP 歌曲，当前为试听片段"))
        }
        _ = await loadResolvedURL(track, url: url, durationMS: data?.time, generation: generation, resumeAt: resumeAt)
    }

    /// Apple Music 目录歌曲（负数 ID）：优先用「自定义音源」里导入的聆澜
    /// Apple Music 插件（卡密 + 服务地址）取完整播放地址；没有卡密或取链
    /// 失败时回落到 Apple 公开试听片段（约 30 秒），至少保证能出声。
    @MainActor
    private func resolveAppleMusicTrack(
        _ track: Track, generation: Int, resumeAt: TimeInterval
    ) async {
        guard let songID = AppleMusicCatalog.appleID(fromTrackID: track.id) else { return }
        let settings = SettingsManager.shared
        var url: URL?
        var full = false
        if !settings.appleTTMLCard.isEmpty {
            url = await AppleMusicCatalog.playbackURL(
                songID: songID,
                card: settings.appleTTMLCard,
                apiOrigin: settings.appleTTMLAPIOrigin)
            full = url != nil
        }
        if url == nil {
            url = await AppleMusicCatalog.previewURL(songID: songID)
        }
        guard generation == resolveGeneration else { return }
        guard let url else {
            lastResolveFailure = String(localized: "无法获取 Apple Music 播放地址")
            PlaybackDiagnostics.shared.failed(trackID: track.id, reason: lastResolveFailure ?? "")
            handleUnplayable(track)
            return
        }
        servedQuality = full ? "Apple Music" : "试听"
        isTrial = !full
        unblockSource = full ? "Apple Music · 聆澜" : nil
        PlaybackDiagnostics.shared.resolved(
            trackID: track.id, route: .official, quality: servedQuality,
            size: nil, bitrate: nil, format: "hls", degraded: nil, url: url)
        if !full {
            ToastCenter.shared.show(String(localized: "未填写聆澜卡密，当前播放 Apple Music 30 秒试听"))
        }
        _ = await loadResolvedURL(track, url: url, durationMS: nil, generation: generation, resumeAt: resumeAt)
    }

    /// 解灰已下线。保留入口只为让失败重试链路保持原样：
    /// 永远返回 false，由调用方走「无法播放」分支。
    /// 缓存层的查询加一道软超时。
    ///
    /// 清理歌曲缓存后播放恢复正常，说明卡住的是这一层：`AudioCache` 是
    /// actor，里面的文件操作既不能取消，也不会因为调用方超时而提前结束；
    /// 缓存目录里条目一多（或某次清理/校验正好占着 actor），`entry()` 就
    /// 会把整条播放链路一直挡在「解析中」，用户看到的是进度 0、永远不响。
    /// 这里到点就当成没有缓存，直接走网络解析——宁可多一次请求，也不能
    /// 因为缓存把歌卡死。
    private func cacheEntryWithDeadline(
        for trackID: Int, requestedQuality: String, allowsUnblock: Bool
    ) async -> AudioCacheEntry? {
        await withCheckedContinuation { continuation in
            let gate = OnceContinuation<AudioCacheEntry?>()
            Task {
                let value = (try? await AudioCache.shared.entry(
                    for: trackID,
                    requestedQuality: requestedQuality,
                    allowsUnblock: allowsUnblock
                )) ?? nil
                gate.resume(continuation, with: value)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
                gate.resume(continuation, with: nil)
            }
        }
    }

    /// 离线副本的查询同理：下载库扫描同样可能被大目录拖住。
    private func offlineLeaseWithDeadline(
        for track: Track, generation: Int, reusing existing: OfflinePlaybackLease?
    ) async -> OfflinePlaybackLease? {
        await withCheckedContinuation { continuation in
            let gate = OnceContinuation<OfflinePlaybackLease?>()
            Task {
                let value = await acquireOfflineLease(
                    for: track, generation: generation, reusing: existing)
                gate.resume(continuation, with: value)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
                gate.resume(continuation, with: nil)
            }
        }
    }

    private func resolveAndLoadUnblocked(
        _ track: Track,
        generation: Int,
        requiresActivePlayback: Bool = false,
        resumeAt: TimeInterval = 0
    ) async -> Bool {
        _ = (track, generation, requiresActivePlayback, resumeAt)
        return false
    }

    /// 官方路径的最后一跳：用导入的脚本再取一次地址。
    ///
    /// 只给试听、或干脆不给地址时调用。成功装上返回 true；脚本也没辙
    /// 就返回 false，交给调用方走原来的失败处理。
    @discardableResult
    private func resolveFromLxFallback(
        _ track: Track, generation: Int, resumeAt: TimeInterval
    ) async -> Bool {
        guard LxPlaybackService.shared.hasEnabledScript else { return false }
        var excluded = lxFailedScriptIDs
        for _ in 0..<3 {
            guard !Task.isCancelled, generation == resolveGeneration else { return false }
            guard let lx = await LxPlaybackService.shared.resolveURL(
                for: track, excluding: excluded) else { return false }
            guard generation == resolveGeneration else { return false }

            servedQuality = lx.quality
            isTrial = false
            lxScriptForCurrentItem = lx.scriptID
            switch lx.platform {
            case "tx": unblockSource = "\(lx.scriptName) · QQ"
            case "kw", "kg": unblockSource = "\(lx.scriptName) · 酷狗"
            default: unblockSource = nil
            }
            PlaybackDiagnostics.shared.resolved(
                trackID: track.id, route: .lx, script: lx.scriptName,
                quality: lx.quality, degraded: lx.degraded, url: lx.url
            )
            announceLxSwitch(lx)
            if case .loaded = await loadResolvedURL(
                track, url: lx.url, durationMS: nil,
                generation: generation, resumeAt: resumeAt
            ) { return true }
            guard generation == resolveGeneration else { return false }
            excluded.insert(lx.scriptID)
            lxFailedScriptIDs.insert(lx.scriptID)
        }
        return false
    }

    /// 换源、降质都要说一声。用户听到音质突然变差却没有任何解释，
    /// 只会以为是「音源没用」。
    private func announceLxSwitch(_ lx: LxResolvedURL) {
        let label = Self.qualityText(lx.quality)
        // 换源必须说清楚：上一个源为什么失败、换到了谁、音质掉没掉。
        // 只报「已换到 xxx」，用户不知道是网络问题还是脚本挂了。
        let reason = lx.previousFailure.map { Self.shortFailure($0) }
        if lx.switched, let reason, lx.degraded {
            ToastCenter.shared.show(String(localized: "上一个音源\(reason)，已换到 \(lx.scriptName) · \(label)"))
        } else if lx.switched, let reason {
            ToastCenter.shared.show(String(localized: "上一个音源\(reason)，已换到 \(lx.scriptName)"))
        } else if lx.switched, lx.degraded {
            ToastCenter.shared.show(String(localized: "已换到 \(lx.scriptName)，音质降至 \(label)"))
        } else if lx.switched {
            ToastCenter.shared.show(String(localized: "已换到 \(lx.scriptName)"))
        } else if lx.degraded {
            ToastCenter.shared.show(String(localized: "已降低音质到 \(label)"))
        }
    }

    /// 把脚本的长错误压成一句能放进 toast 的话。
    private static func shortFailure(_ message: String) -> String {
        if message.contains("超时") || message.lowercased().contains("timeout") {
            return String(localized: "超时")
        }
        if message.contains("频繁") || message.contains("限流") || message.contains("429") {
            return String(localized: "被限流")
        }
        if message.contains("没有给出播放地址") {
            return String(localized: "拿不到地址")
        }
        let firstLine = message.split(separator: "\n").first.map(String.init) ?? message
        return firstLine.count > 24 ? String(firstLine.prefix(24)) + "…" : firstLine
    }

    /// 下一个更低的档位。`nil` 表示已经到底，不能再降。
    static func lowerQuality(after quality: String?) -> String? {
        switch quality?.lowercased() {
        case "master", "jymaster", "flac24bit", "hires": return "flac"
        case "flac", "lossless": return "320k"
        case "320k", "exhigh": return "192k"
        case "192k", "higher": return "128k"
        default: return nil
        }
    }

    static func qualityText(_ quality: String?) -> String {
        switch quality?.lowercased() {
        case nil, "": return "未知音质"
        case "standard", "128k": return "128K"
        case "higher", "192k": return "192K"
        case "exhigh", "320k": return "320K"
        case "lossless", "flac": return "无损"
        case "hires", "flac24bit": return "Hi-Res"
        case "jymaster", "master": return "母带"
        case "sky": return "沉浸环绕"
        default: return quality ?? "未知音质"
        }
    }

    private func handleUnplayable(_ track: Track) {
        consecutiveFailures += 1
        let reason = lastResolveFailure
            ?? lastRefusalCode.map { String(localized: "网易云未给出播放地址（\($0)）") }
            ?? String(localized: "没有取到播放地址")
        ToastCenter.shared.show(
            String(localized: "《\(track.name)》无法播放：\(reason)"))
        // 不自动跳到下一首。用户要的是「为什么这首放不了」，连续跳歌只会
        // 让画面一直切，最后停在他根本没选的曲目上，原因也一闪而过。
        isPlaying = false
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        // 失败后把「坏脚本」名单清掉：用户再点一次播放就是一次干净的重试。
        lxFailedScriptIDs.removeAll()
        lxScriptForCurrentItem = nil
        itemRetryGeneration = nil
        persistState()
    }

    private func loadResolvedURL(
        _ track: Track,
        url: URL,
        durationMS: Int?,
        generation: Int,
        resumeAt: TimeInterval = 0
    ) async -> ResolvedURLLoadResult {
        // Skip a CDN host that just failed to connect (see CDNHost).
        let remote = CDNHost.preferred(for: url)

        let asset = Self.makeAsset(url: remote, quality: servedQuality)
        // 不再挂 CachingAudioResourceLoader：播放器只读网络，不往磁盘写。
        // 缓存由后台队列负责（见 BackgroundAudioCache），播放这条链路保持干净。
        let result = await installResolvedAsset(
            asset,
            for: track,
            generation: generation,
            durationMS: durationMS,
            remoteURL: remote,
            resourceLoader: nil,
            resumeAt: resumeAt
        )
        return result
    }

    private func loadFallbackCache(
        for track: Track,
        generation: Int,
        allowsUnblock: Bool,
        resumeAt: TimeInterval = 0
    ) async -> Bool {
        do {
            guard let cached = try await AudioCache.shared.fallbackEntry(
                for: track.id,
                allowsUnblock: allowsUnblock
            ) else { return false }
            guard generation == resolveGeneration else { return true }
            let lease = await AudioCache.shared.retain(cached)
            guard generation == resolveGeneration else {
                releaseAudioCacheLease(lease)
                return true
            }
            servedQuality = cached.metadata.servedQuality
            if case .unblock(let source) = cached.metadata.source {
                unblockSource = source
            }
            _ = await installResolvedAsset(
                Self.makeAsset(url: cached.fileURL, quality: cached.metadata.servedQuality),
                for: track,
                generation: generation,
                durationMS: nil,
                cacheLease: lease,
                resumeAt: resumeAt
            )
            return true
        } catch {
            print("Audio cache fallback lookup failed: \(error)")
            return false
        }
    }

    private func installResolvedAsset(
        _ asset: AVURLAsset,
        for track: Track,
        generation: Int,
        durationMS: Int?,
        remoteURL: URL? = nil,
        resourceLoader: CachingAudioResourceLoader? = nil,
        cacheLease: UUID? = nil,
        offlineLease: OfflinePlaybackLease? = nil,
        resumeAt: TimeInterval = 0
    ) async -> ResolvedURLLoadResult {
        if usesAutoMixEngine {
            return await installOnAutoMix(
                asset, for: track, generation: generation, durationMS: durationMS,
                remoteURL: remoteURL, cacheLease: cacheLease, offlineLease: offlineLease,
                resumeAt: resumeAt)
        }
        // Resolve the audio track before the item goes live: an audio mix attached
        // after playback starts is silently ignored. The one tap now drives both
        // the spectrum and iOS equalizer, so local/cache/offline assets take the
        // same path as remote streams. Unsupported sources still play untouched.
        let assetTrack = await loadAudioTrack(from: asset, timeout: 2)
        guard generation == resolveGeneration,
              resourceLoader.map({ pendingAudioResourceLoader === $0 }) ?? true else {
            resourceLoader?.cancel()
            if let cacheLease {
                releaseAudioCacheLease(cacheLease)
            }
            if let offlineLease { Task { try? await OfflineStore.shared.release(offlineLease) } }
            return .superseded
        }

        let item = AVPlayerItem(asset: asset)
        if let assetTrack,
           let mix = AudioSpectrum.shared.makeAudioMix(for: assetTrack) {
            item.audioMix = mix
        } else {
            AudioSpectrum.shared.markUntappable()
        }

        itemStatusObservation?.invalidate()
        let sourceID = currentUnblockSourceID
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            switch item.status {
            case .readyToPlay:
                Task { @MainActor in
                    self?.itemBecameReady(generation: generation)
                }
            case .failed:
                let error = item.error
                Task { @MainActor in
                    if let sourceID {
                        self?.handleUnblockItemFailure(track: track, generation: generation, sourceID: sourceID)
                    } else {
                        self?.handleItemFailure(
                            track: track,
                            generation: generation,
                            remoteURL: remoteURL,
                            durationMS: durationMS,
                            error: error
                        )
                    }
                }
            default:
                break
            }
        }

        if let old = endObserver {
            NotificationCenter.default.removeObserver(old)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleItemEnded()
            }
        }
        let previousResourceLoader = audioResourceLoader
        let previousCacheLease = audioCacheLease
        let previousOfflineLease = offlinePlaybackLease
        if resourceLoader != nil {
            pendingAudioResourceLoader = nil
        }
        audioResourceLoader = resourceLoader
        audioCacheLease = cacheLease
        offlinePlaybackLease = offlineLease
        engine.replaceCurrentItem(with: item)
        previousResourceLoader?.cancel()
        if let previousCacheLease {
            releaseAudioCacheLease(previousCacheLease)
        }
        if let previousOfflineLease { Task { try? await OfflineStore.shared.release(previousOfflineLease) } }
        if resumeAt > 0 {
            // The item's own length when known; the published duration may
            // still belong to the previous song or be unknown.
            let length = durationMS.map { TimeInterval($0) / 1000 } ?? duration
            let time = CMTime(seconds: length > 0.1 ? min(resumeAt, length - 0.1) : resumeAt, preferredTimescale: 600)
            _ = await engine.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            guard generation == resolveGeneration else { return .superseded }
        }
        if isPlaying {
            engine.play()
            armStallWatchdog(generation: generation)
            scrobbleStartIfNeeded()
        }

        if let durationMS, durationMS > 0 {
            duration = TimeInterval(durationMS) / 1000
            NowPlayingManager.shared.updateMetadata(for: track, duration: duration)
        }
        return .loaded
    }

    /// AVFoundation 对 FLAC 流默认只按估算值处理时长：拖动进度条时，它按
    /// 估算出的码率把「秒」换算成字节偏移去落点，落下去的位置和它回报的
    /// 秒数能差几十秒，而 `currentTime()` 仍然返回目标时间。歌词跟的是
    /// `currentTime()`，于是无损/以上的歌一 seek 就和人声错开；恢复上次
    /// 进度、手动拖动都会触发，错开之后整首都不再对齐。
    ///
    /// 打开 `AVURLAssetPreferPreciseDurationAndTimingKey` 后，AVFoundation
    /// 会按 FLAC 帧索引落点，时间轴与音频一致。代价是起播前要先扫一遍
    /// 文件，所以只对无损及以上开启；mp3/320k 不付这个代价。
    private static func needsPreciseTiming(quality: String?, url: URL) -> Bool {
        if url.pathExtension.lowercased() == "flac" { return true }
        switch quality?.lowercased() {
        case "lossless", "flac", "hires", "flac24bit", "master", "jymaster", "sky":
            return true
        default:
            return false
        }
    }

    private static func makeAsset(url: URL, quality: String?) -> AVURLAsset {
        guard needsPreciseTiming(quality: quality, url: url) else {
            return AVURLAsset(url: url)
        }
        return AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
    }

    private func handleUnblockItemFailure(
        track: Track,
        generation: Int,
        sourceID: AudioSourceID
    ) {
        guard generation == resolveGeneration,
              currentTrack?.id == track.id,
              currentUnblockSourceID == sourceID
        else { return }

        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        currentUnblockSourceID = nil
        unblockSource = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        AudioSpectrum.shared.beginPreparing()

        guard isPlaying else {
            return
        }

        Task {
            let loaded = await resolveAndLoadUnblocked(
                track,
                generation: generation,
                requiresActivePlayback: true
            )
            guard isPlaying else { return }
            guard loaded else {
                guard generation == resolveGeneration else { return }
                handleUnplayable(track)
                return
            }
        }
    }

    /// The song is playing for real: the failure streak is over.
    private func itemBecameReady(generation: Int) {
        guard generation == resolveGeneration else { return }
        consecutiveFailures = 0
    }

    /// 音频流卡在 `.waitingToPlayAtSpecifiedRate` 时，`isPlaying` 仍是 true：
    /// 界面显示在播、时长停在 0:00，而歌词会按墙钟自己往下走。10 秒还没
    /// 有任何进度就当作加载失败——暂停并把原因写进播放信息，别让用户对着
    /// 一个「正在播放」的假象。
    private func armStallWatchdog(generation: Int) {
        stallWatchdog?.cancel()
        stallWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled else { return }
            guard self.isPlaying, generation == self.resolveGeneration else { return }
            let seconds = self.engine.currentTime().seconds
            guard !(seconds.isFinite && seconds > 0.3) else { return }
            let trackID = self.currentTrack?.id
            self.pause()
            if let trackID {
                PlaybackDiagnostics.shared.failed(
                    trackID: trackID,
                    reason: String(localized: "音频流加载超时：10 秒内没有收到任何音频数据")
                )
            }
            ToastCenter.shared.show(String(localized: "音频加载超时，已暂停"))
        }
    }

    /// An upstream stream or a cached file failed. The song gets one reload,
    /// resuming where it stopped: on the CDN twin when the host could not be
    /// reached (the caching loader already swaps hosts itself, so this covers
    /// streams that bypass it), otherwise from a freshly resolved URL, since a
    /// signature may have expired, the network changed, or the local file
    /// was bad. With no network at all, or when the reload fails for lack of
    /// one, a downloaded copy takes over; any other second failure goes to the
    /// third-party sources, then skips.
    private func handleItemFailure(
        track: Track,
        generation: Int,
        remoteURL: URL?,
        durationMS: Int?,
        error: Error?
    ) {
        guard generation == resolveGeneration,
              currentTrack?.id == track.id,
              currentUnblockSourceID == nil
        else { return }

        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        let connectivity = error.map(ConnectivityFailure.matches) ?? false

        // LX 给的地址放不出来（CDN 403、格式不支持、签名过期）：把脚本记进
        // 黑名单，后面的 resolveAndLoad 就会自动去要下一个脚本的地址。
        // 注意不要在这里清 itemRetryGeneration：清掉之后「取到地址 → 播放
        // 失败 → 换源 → 又取到 → 又失败」会无限循环，界面在官方/LX 之间闪，
        // 主线程被拖死。保留它，每首歌最多自动恢复一次。
        if let lxID = lxScriptForCurrentItem {
            // 这条地址打不开了：把这首歌的全部地址缓存条目清掉。缓存
            // 命中会绕过脚本黑名单，不在这里清，同一条死链会在降档和
            // 换源之间被反复命中，表现就是「对着同一个音源一直换源」。
            MusicURLCache.removeAll(forTrackID: track.id)
            // 对齐 LX-Y 的失败策略：先 lowerQuality（逐级到底），再 toggleSource。
            // 同一个地址打不开通常是这一档的 CDN 拒绝（flac 403、签名过期），
            // 换脚本未必有用，降一档往往立刻能播。上限 4 次覆盖
            // flac → 320k → 192k → 128k，不会和换源叠成死循环。
            if lowerQualityAttempts < 4,
               let lower = Self.lowerQuality(after: servedQuality) {
                lowerQualityAttempts += 1
                let name = LxScriptStore.shared.enabledScripts
                    .first { $0.id == lxID }?.name ?? (unblockSource ?? "LX")
                lxScriptForCurrentItem = nil
                unblockSource = nil
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: name, quality: "-",
                    error: String(localized: "地址无法播放，降到 \(Self.qualityText(lower)) 重试"))
                let resumeAt = progress > 1 ? progress : 0
                Task {
                    await resolveAndLoad(
                        track, generation: generation,
                        resumeAt: resumeAt, qualityOverride: lower)
                }
                return
            }
            // 2. togglePlatform：脚本只声明 wy，这一档对我们没有可选项。
            // 3. playNext：LX-Y 的默认顺序里它在 toggleSource 之前。
            if !didAutoAdvanceOnFailure {
                didAutoAdvanceOnFailure = true
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: "LX", quality: "-",
                    error: String(localized: "地址无法播放，按失败策略播下一首"))
                Task { @MainActor [weak self] in
                    guard let self, generation == self.resolveGeneration else { return }
                    // 队列只有这一首时 next() 会回到自己，别自转。
                    guard self.nextCandidates().first?.track.id != track.id else { return }
                    self.next()
                }
                return
            }
            // 4. toggleSource：走到这里说明下一首也放不出来，再换脚本。
            lxFailedScriptIDs.insert(lxID)
            lxScriptForCurrentItem = nil
            let name = unblockSource ?? "LX"
            unblockSource = nil
            PlaybackDiagnostics.shared.note(
                trackID: track.id,
                script: name,
                quality: "-",
                error: String(localized: "地址无法播放，已换源")
            )
        }

        guard itemRetryGeneration != generation else {
            if connectivity {
                handleConnectivityItemFailure(track: track, generation: generation)
                return
            }
            Task {
                guard SettingsManager.shared.canResolveUnblockedTracks,
                      await resolveAndLoadUnblocked(track, generation: generation) else {
                    guard generation == resolveGeneration else { return }
                    handleUnplayable(track)
                    return
                }
            }
            return
        }
        itemRetryGeneration = generation
        let twin = remoteURL.flatMap { url in
            error.flatMap { CDNHost.failover(from: url, after: $0) }
        }
        // No network at all: the downloaded copy is the only way on.
        if twin == nil, connectivity, usesOfflineQueue {
            handleConnectivityItemFailure(track: track, generation: generation)
            return
        }
        AudioSpectrum.shared.beginPreparing()
        let resumeAt = progress > 1 ? progress : 0
        Task {
            if let twin {
                _ = await loadResolvedURL(track, url: twin, durationMS: durationMS, generation: generation, resumeAt: resumeAt)
            } else {
                await resolveAndLoad(track, generation: generation, skipsLocalCopies: remoteURL == nil, resumeAt: resumeAt)
            }
        }
    }

    private func releaseAudioCacheLease(_ leaseID: UUID) {
        Task {
            do {
                try await AudioCache.shared.release(leaseID)
            } catch {
                print("Audio cache could not release its playback lease: \(error)")
            }
        }
    }

    private func releaseCurrentPlaybackResources() {
        let resourceLoader = audioResourceLoader
        let cacheLease = audioCacheLease
        audioResourceLoader = nil
        audioCacheLease = nil
        resourceLoader?.cancel()
        if let cacheLease {
            releaseAudioCacheLease(cacheLease)
        }
        releaseOfflineLease()
    }

    /// Resolves the asset's audio track, giving up after `timeout` so a slow or
    /// uncooperative source delays playback no longer than it would today.
    private func loadAudioTrack(from asset: AVURLAsset, timeout: TimeInterval) async -> AVAssetTrack? {
        await withTaskGroup(of: AVAssetTrack?.self) { group in
            group.addTask {
                // 同步 API：AVFoundation 的 async loadTracks 桥接在
                // LiveContainer 这类非标准宿主里会 BRK 闪退（取链成功后
                // 第一次走到这里）。deprecated 但稳定；跑在后台任务里，
                // 不卡主线程，超时仍由下面的 sleep 任务兜底。
                asset.tracks(withMediaType: .audio).first
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 开播 7 秒后把下一首的歌词先解析好。自动混音交接时 `loadLyrics`
    /// 直接命中缓存上屏，不再出现「混音过来几秒才逐字、还是错的」。
    private func scheduleLyricPreload() {
        lyricPreloadTask?.cancel()
        guard !usesOfflineQueue else { return }
        lyricPreloadTask = Task { [weak self] in
            // 2 秒就够让当前这首自己的歌词先落地了；再晚，用户在第 3–6 秒
            // 切歌时预加载还没开始，新歌就得现场匹配（几秒空白）。
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.isPlaying,
                  let current = self.currentTrack else { return }
            let next: Track?
            if self.isFMMode {
                next = self.fmUpcoming.first
            } else if let first = self.playNextList.first {
                next = first
            } else if self.activeQueue.indices.contains(self.currentIndex + 1) {
                next = self.activeQueue[self.currentIndex + 1]
            } else if self.repeatMode == .all, let first = self.activeQueue.first,
                      first.id != current.id {
                // 列表循环：最后一首的下一首是第一首，预加载要跟播放器一致。
                next = first
            } else {
                next = nil
            }
            guard let next, next.id != current.id,
                  self.preloadedLyrics[next.id] == nil else { return }
            guard let resolved = await LyricResolver.shared.resolve(
                track: next, options: SettingsManager.shared.lyricMatchOptions) else { return }
            guard !Task.isCancelled else { return }
            self.preloadedLyrics[next.id] = resolved
            // 只留最近两份，别把整条队列的歌词都驻留在内存里。
            if self.preloadedLyrics.count > 2 {
                self.preloadedLyrics.removeValue(forKey: current.id)
            }
        }
    }

    private func loadLyrics(for track: Track, generation: Int) async {
        lyricsPhase = .loading
        let scope = offlineAccountScope
        // 预加载命中（开播 7 秒后后台解析过下一首）：直接上屏。
        if let preloaded = preloadedLyrics.removeValue(forKey: track.id) {
            publishLyrics(preloaded, track: track, scope: scope)
            return
        }
        // 离线缓存和在线解析并行跑（上游 0.4.1 #254）：重启后离线库的首次
        // 扫描很慢，串行等它会让歌词晚 4–5 秒才出现。谁先回来谁先上屏，
        // 在线结果到了再覆盖缓存那份。
        let resolverTask = Task {
            await LyricResolver.shared.resolve(
                track: track, options: SettingsManager.shared.lyricMatchOptions)
        }
        let savedTask: Task<Void, Never>? = scope.map { scope in
            Task { [weak self] in
                guard let saved = await OfflineMetadataStore.shared.lyrics(
                    trackID: track.id, scope: scope) else { return }
                guard let self, !Task.isCancelled,
                      self.currentTrack?.id == track.id,
                      self.lyricsPhase != .loaded else { return }
                self.lyricsTrackID = track.id
                self.lyrics = LyricsParser.parse(saved)
                self.lyricOrigin = LyricOrigin(
                    platform: .netease,
                    format: (saved.yrc?.lyric?.isEmpty == false) ? .yrc : .lrc,
                    timeShiftMS: 0)
                self.updateLyricsCursor(at: self.progress)
                if self.lyrics?.isEmpty == false { self.lyricsPhase = .loaded }
            }
        }
        guard !usesOfflineQueue else {
            _ = await savedTask?.value
            if lyrics?.isEmpty != false { lyricsPhase = .empty }
            return
        }
        // 解析器无结构化运行：UI 等待超时绝不取消它。
        //
        // 智能匹配要串好几个平台再逐条校验，十秒经常不够；而被取消的
        // 解析不进缓存，下一首切回来又要从头慢一遍——「歌词一直不出来」
        // 就是它。超时只把界面交给空态，解析器继续跑，迟到的结果照样
        // 发布（这首歌还在当前位置时）。
        var resolved = await Self.waitForLyrics(resolverTask, seconds: 20)
        guard !Task.isCancelled, generation == resolveGeneration else { return }
        if let resolved {
            publishLyrics(resolved, track: track, scope: scope)
            return
        }
        // 已经有离线缓存的那份就留着，别为了「没搜到更好的」把它清掉。
        if lyrics?.isEmpty != false { lyricsPhase = .empty }
        // 迟到的结果：解析器没被取消，继续等它跑完，但只再给 6 秒。
        // 某个平台的请求偶尔会挂死（没有请求级超时），无界等待的表现
        // 就是「这首歌词永远不出来，重进播放页才好」。
        resolved = await Self.waitForLyrics(resolverTask, seconds: 6)
        guard !Task.isCancelled, generation == resolveGeneration,
              currentTrack?.id == track.id else { return }
        if let resolved {
            publishLyrics(resolved, track: track, scope: scope)
            return
        }
        // 第一轮没结果：整轮重试一次。多半是网络抖动或平台挂死，
        // 重开一轮通常就能拿到；仍然失败才把这首歌判成没词。
        // 重试前先取消第一轮：actor 会把并发的第二次 resolve 排在
        // 挂死的那次后面，不取消就等于没重试。
        resolverTask.cancel()
        let retryTask = Task {
            await LyricResolver.shared.resolve(
                track: track, options: SettingsManager.shared.lyricMatchOptions)
        }
        resolved = await Self.waitForLyrics(retryTask, seconds: 20)
        guard !Task.isCancelled, generation == resolveGeneration,
              currentTrack?.id == track.id else { return }
        if let resolved {
            publishLyrics(resolved, track: track, scope: scope)
        }
    }

    /// 歌词发布统一出口：归属标记、解析状态、离线留存都在这一处。
    private func publishLyrics(_ resolved: ResolvedLyric, track: Track, scope: String?) {
        lyricsTrackID = track.id
        lyrics = resolved.lyrics
        lyricOrigin = resolved.origin
        // 新一份基准歌词上屏，旧 TTML 必须先撤掉：它是对上一份词做的
        // 版本校验，留着重装会把两套时间轴叠在一起。
        lyricTTML = nil
        updateLyricsCursor(at: progress)
        lyricsPhase = .loaded
        if let scope, let response = resolved.neteaseResponse,
           DownloadManager.shared.isDownloaded(trackID: track.id) {
            Task {
                await OfflineMetadataStore.shared.keepPlaybackData(
                    track: track, lyrics: response, scope: scope)
            }
        }
        if let rawTTML = resolved.rawTTML {
            installTTML(rawTTML, track: track, baseline: resolved.lyrics)
        } else {
            startTTMLUpgrade(track: track, baseline: resolved.lyrics)
        }
    }

    /// Apple Music 拿到的原始 TTML 直接交给 MelismaKit：对唱、伴唱、ruby
    /// 都在文档里，转成 ParsedLyrics 会丢声部信息。
    private func installTTML(_ raw: String, track: Track, baseline: ParsedLyrics) {
        ttmlTask?.cancel()
        let generation = resolveGeneration
        ttmlTask = Task { [weak self] in
            guard let document = try? await TTMLDecoder().decodeAsync(Data(raw.utf8)),
                  !document.groups.isEmpty else { return }
            // 时间里有 NaN/inf 的文档宁可不用：渲染器布局会把它转 Int，
            // 直接崩在歌词页。让它退回平台解析出来的那份。
            guard document.groups.allSatisfy({ group in
                group.main.range.start.isFinite
                    && (group.main.range.end?.isFinite ?? true)
                    && group.main.words.allSatisfy {
                        $0.range.start.isFinite && ($0.range.end?.isFinite ?? true)
                    }
            }) else { return }
            guard !Task.isCancelled, let self else { return }
            guard generation == self.resolveGeneration,
                  self.currentTrack?.id == track.id,
                  self.lyricsTrackID == track.id else { return }
            // TTML 本身没有翻译时，把匹配层从网易云 / QQ 补好的翻译合回
            // 文档；按 group id 对应，背景和声部结构不变。
            var merged = document
            Self.mergeTranslations(from: baseline, into: &merged)
            // Apple 文档和匹配层用的是同一份 TTML，正常情况下差值为 0；
            // 真正有偏移时仍按版本校验的结果平移。
            var shift: TimeInterval = 0
            if let checked = LyricMatching.verify(
                baseline: baseline, candidate: TTMLProvider.parsed(from: merged)),
               checked.shift.isFinite {
                shift = checked.shift
            }
            self.lyricTTML = TTMLPresentation(document: merged, shift: shift)
        }
    }

    private static func mergeTranslations(
        from parsed: ParsedLyrics, into document: inout LyricsDocument
    ) {
        for line in parsed.lines {
            guard let text = line.translation, !text.isEmpty,
                  document.groups.indices.contains(line.id) else { continue }
            guard document.groups[line.id].main.translations.isEmpty else { continue }
            document.groups[line.id].main.translations = [
                MelismaKit.LyricTextLayer(language: "zh-Hans", text: text)
            ]
        }
    }

    /// 在后台尝试把这份歌词升级成 TTML。
    ///
    /// 不阻塞、不改变 `lyricsPhase`：取不到就保持现状，用户看不到任何
    /// 等待或失败提示。TTML 的价值只在「有对唱 / 伴唱 / 更细的逐字」，
    /// 没有它，平台那份逐字歌词本来就已经可用。
    private func startTTMLUpgrade(track: Track, baseline: ParsedLyrics) {
        ttmlTask?.cancel()
        guard SettingsManager.shared.onlineTTMLLyrics,
              !usesOfflineQueue,
              !baseline.lines.isEmpty else { return }
        let generation = resolveGeneration
        ttmlTask = Task { [weak self] in
            guard let upgrade = await TTMLProvider.upgrade(track: track, baseline: baseline)
            else { return }
            guard !Task.isCancelled, let self else { return }
            // 歌曲、代数、歌词归属三重校验：等待期间切歌、重开、或歌词被
            // 换成另一份，这份 TTML 都不再属于当前画面。
            guard generation == self.resolveGeneration,
                  self.currentTrack?.id == track.id,
                  self.lyricsTrackID == track.id else { return }
            self.lyricTTML = TTMLPresentation(
                document: upgrade.document, shift: upgrade.shift)
            self.lyricOrigin = upgrade.origin
        }
    }

    /// 等一个任务，最多 `seconds` 秒；超时只取消「等待」，不取消任务本身。
    private static func waitForLyrics(
        _ task: Task<ResolvedLyric?, Never>, seconds: Double
    ) async -> ResolvedLyric? {
        await withTaskGroup(of: ResolvedLyric?.self) { group in
            group.addTask { await task.value }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 歌词解析有十秒上限。
    ///
    /// 智能匹配会先取网易云、再并行搜 QQ / 酷狗、再逐条校验，接口一慢
    /// 就是几十秒。播放页不能一直转圈，超时后交给空态和重试按钮。
    private static func resolveLyrics(
        track: Track, options: LyricMatchOptions
    ) async -> ResolvedLyric? {
        await withTaskGroup(of: ResolvedLyric?.self) { group in
            group.addTask {
                await LyricResolver.shared.resolve(track: track, options: options)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 歌词页「重试」按钮。同一首歌重新走一次匹配，不走缓存里的失败结果。
    func retryLyrics() {
        guard let track = currentTrack else { return }
        lyricsTask?.cancel()
        lyricsPhase = .loading
        let generation = resolveGeneration
        lyricsTask = Task { await loadLyrics(for: track, generation: generation) }
    }

    // MARK: - Offline playback

    /// Downloads belong to one account; see `activateAccount`.
    private var offlineAccountScope: String? { AccountStore.shared.offlineScope }
    private var usesOfflineQueue: Bool { networkState.isKnown && !networkState.connected }

    private func nextCandidates() -> [PlaybackQueueCandidate] {
        PlaybackQueuePlan.next(queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                               fm: fmUpcoming, isFM: isFMMode, repeatAll: repeatMode == .all)
    }

    /// Everything the prefetch window depends on. `@Published` fires before
    /// the value lands, so the update itself waits for the next turn.
    private func observePrefetchInputs() {
        let player: [AnyPublisher<Void, Never>] = [
            $queue.map { _ in }.eraseToAnyPublisher(), $shuffledQueue.map { _ in }.eraseToAnyPublisher(),
            $shuffleEnabled.map { _ in }.eraseToAnyPublisher(), $playNextList.map { _ in }.eraseToAnyPublisher(),
            $currentIndex.map { _ in }.eraseToAnyPublisher(), $currentTrack.map { _ in }.eraseToAnyPublisher(),
            $fmUpcoming.map { _ in }.eraseToAnyPublisher(), $isFMMode.map { _ in }.eraseToAnyPublisher(),
            $repeatMode.map { _ in }.eraseToAnyPublisher(), $isPlaying.map { _ in }.eraseToAnyPublisher(),
            $isBuffering.map { _ in }.eraseToAnyPublisher(),
        ]
        let environment: [AnyPublisher<Void, Never>] = [
            DownloadManager.shared.$network.map { _ in }.eraseToAnyPublisher(),
            DownloadManager.shared.$jobs.map { _ in }.eraseToAnyPublisher(),
            SettingsManager.shared.$enableAudioCache.map { _ in }.eraseToAnyPublisher(),
            SettingsManager.shared.$audioQuality.map { _ in }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(player + environment)
            .sink { [weak self] _ in self?.scheduleUpdatePrefetch() }
            .store(in: &prefetchObservations)
    }

    private func scheduleUpdatePrefetch() {
        guard !prefetchUpdateScheduled else { return }
        prefetchUpdateScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.prefetchUpdateScheduled = false
            self.updatePrefetch()
        }
    }

    private func updatePrefetch() {
        // 插播 / 队列 / 下一首变了，AutoMix 要重新评估预配的那一首：
        // 用户点「下一首播放」之后，旧目标即使已经准备好也要丢掉，
        // 换成新的下一首重新解析、下载和打点。`schedulePrefetch` 幂等，
        // 目标没变时不会重装。
        autoMixBackend?.schedulePrefetch()
        // 预加载只做两件事：提前解析下一首直链、提前解析歌词。
        // 不再后台下载音频文件——下载会占带宽、拖慢正在播放的这首，切歌
        // 收益反而不如一次 URL 解析；离线缓存仍由播放时的缓存代理按需写入。
        queuePrefetcher.update(nil)
        guard isPlaying, !isBuffering,
              SettingsManager.shared.preloadsNextTrack,
              let current = currentTrack else { return }
        armNextTrackPreload(for: current.id)
    }

    /// 预加载的计时器：一首歌只装一次。
    ///
    /// 必须等当前这首真正出声之后再向脚本要下一首。JSC 的执行是同步的，
    /// 主播放还在取链时再发一个请求，两个请求会在同一个脚本的队列上排队，
    /// 表现就是「点播放先卡几秒」。等出声、进度过 2 秒、并且没有主解析
    /// 在跑，才启动预解析——用户感知不到，也不会抢手机性能。
    private func armNextTrackPreload(for trackID: Int) {
        guard preloadArmTrackID != trackID else { return }
        preloadArmTrackID = trackID
        preloadTask?.cancel()
        preloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // 最多等 20 秒；一直没出声（取链失败/用户暂停）就不预解析了。
            var waited = 0.0
            while waited < 20 {
                try? await Task.sleep(for: .seconds(0.5))
                waited += 0.5
                guard !Task.isCancelled, self.currentTrack?.id == trackID else { return }
                if self.isAudiblyPlaying, self.progress >= 2, self.activeResolveCount == 0 {
                    break
                }
            }
            guard !Task.isCancelled, self.currentTrack?.id == trackID else { return }
            guard self.isAudiblyPlaying, self.progress >= 2 else { return }
            _ = await self.preloadNextTrackURL()

            // 歌词比直链更早被需要（切歌瞬间就要用），出声后再多等一拍。
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self.currentTrack?.id == trackID else { return }
            await self.preloadNextLyrics()
        }
    }

    /// 提前向 LX 要下一首的直链，只存 URL：不下载、不创建 item、不改任何
    /// 播放状态（旧版播放器的做法）。失败完全静默，绝不影响当前播放。
    ///
    /// - Returns: 是否已拿到可用地址（含已有缓存）。
    @discardableResult
    private func preloadNextTrackURL() async -> Bool {
        guard SettingsManager.shared.preloadsNextTrack else { return false }
        guard let next = nextCandidates().first?.track else { return false }
        guard next.id != currentTrack?.id, !next.isCloud, next.programID == nil else { return false }
        if let cached = preloadedURLs[next.id],
           Date().timeIntervalSince(cached.timestamp) < preloadURLTTL { return true }
        guard LxPlaybackService.shared.hasEnabledScript else { return false }
        // 当前这首歌还在解析：这一轮让出，交给调用方的退避重试，别和主播放
        // 抢同一个脚本。以前直接 return 且不再补，等于预加载永久失效。
        guard activeResolveCount == 0 else { return false }

        preloadURLTask?.cancel()
        let task = Task { [weak self] in
            // silent：预解析不能改 lastError / 播放信息里的脚本名，也不能
            // 往当前这首歌的解析记录里写条目——那会让面板出现「2 次」和
            // 一条与当前播放无关的失败。
            guard let lx = await LxPlaybackService.shared.resolveURL(
                for: next, silent: true) else { return }
            guard let self, !Task.isCancelled else { return }
            // 已经切到这首了：让它走正常播放路径，别再塞缓存。
            guard self.currentTrack?.id != next.id else { return }
            // 地址立刻入缓存：探测如果挡在写入前，慢 CDN 一次 HEAD 就能
            // 吃掉 3 秒——切歌时缓存常常还没落，「秒播」变成「等几秒再
            // 解析」。可达性验证放后台跑，确认死了再删条目。
            self.preloadedURLs[next.id] = PreloadedURL(
                url: lx.url, timestamp: Date(),
                scriptID: lx.scriptID, scriptName: lx.scriptName,
                quality: lx.quality, platform: lx.platform)
            // 最多留三首，避免无限增长。
            if self.preloadedURLs.count > 3,
               let oldest = self.preloadedURLs.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                self.preloadedURLs[oldest] = nil
            }
            Task { @MainActor [weak self] in
                let alive = await Self.probePreloadedURL(lx.url)
                guard !alive, let self else { return }
                // 只有还是这条地址时才删：期间可能已经换过一轮解析。
                if self.preloadedURLs[next.id]?.url == lx.url {
                    self.preloadedURLs[next.id] = nil
                }
            }
        }
        preloadURLTask = task
        await task.value
        return preloadedURLs[next.id] != nil
    }

    /// 预解析地址的轻量可达性探测。
    ///
    /// 只发 HEAD，不下载内容：有的 CDN 对 flac 直链会返回 403（缺 UA /
    /// 签名过期），AVPlayer 拿到才发现，只能重新解析。用 3 秒预算探一次，
    /// 明显不可用的地址不写进缓存，切歌时就不会先失败一次。
    private nonisolated static func probePreloadedURL(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            // 405：节点不支持 HEAD，不代表不能播，按可用处理。
            if http.statusCode == 405 { return true }
            return (200..<400).contains(http.statusCode)
        } catch {
            // 超时/断网不当作死链：宁可带着它去切歌，也别丢掉能用的地址。
            return true
        }
    }

    private func preloadNextLyrics() async {
        guard SettingsManager.shared.preloadsNextTrack,
              let next = nextCandidates().first?.track,
              preloadedLyricTrackID != next.id else { return }
        preloadedLyricTrackID = next.id
        _ = await LyricResolver.shared.resolve(
            track: next, options: SettingsManager.shared.lyricMatchOptions)
    }

    /// A downloaded copy of the track. Online it must match the chosen quality
    /// or better; offline, any quality will do.
    private func acquireOfflineLease(for track: Track, generation: Int, reusing lease: OfflinePlaybackLease? = nil,
                                     anyQuality: Bool = false) async -> OfflinePlaybackLease? {
        let scope = offlineAccountScope
        var lease = lease
        if lease == nil, let scope {
            lease = try? await OfflineStore.shared.acquire(accountScope: scope, trackID: track.id,
                preferredQuality: SettingsManager.shared.audioQuality.rawValue,
                allowLowerQuality: anyQuality || !networkState.connected)
        }
        guard let lease else { return nil }
        guard generation == resolveGeneration, scope == offlineAccountScope,
              lease.descriptor.identity.accountScope == scope else {
            try? await OfflineStore.shared.release(lease)
            return nil
        }
        return lease
    }

    /// 直接播本机缓存下来的整首文件。文件由 `EngineAudioCache` 管理，
    /// 没有下载租约；查找时已按 LRU 触碰过，正常播放不会在途中被淘汰。
    private func playCachedFile(_ url: URL, quality: String?, for track: Track,
                                generation: Int, resumeAt: TimeInterval = 0) async {
        servedQuality = quality
        _ = await installResolvedAsset(
            Self.makeAsset(url: url, quality: quality), for: track,
            generation: generation, durationMS: nil, resumeAt: resumeAt)
    }

    private func playOfflineFile(_ lease: OfflinePlaybackLease, for track: Track, generation: Int,
                                 resumeAt: TimeInterval = 0) async {
        servedQuality = lease.descriptor.identity.quality
        _ = await installResolvedAsset(Self.makeAsset(url: lease.url, quality: lease.descriptor.identity.quality), for: track, generation: generation,
                                       durationMS: Int(lease.descriptor.duration * 1000),
                                       offlineLease: lease, resumeAt: resumeAt)
    }

    /// The stream died for lack of network. A download of the same song picks
    /// up where it stopped; otherwise the song is reported or skipped.
    private func handleConnectivityItemFailure(track: Track, generation: Int) {
        guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
        let position = max(progress, livePlaybackTime)
        resolveGeneration += 1
        let recovery = resolveGeneration
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        // 恢复流程换了 resolve 代数：本曲还在路上的歌词任务会因为代数
        // 不匹配被整条丢弃，而恢复路径不会再启动一次——用户看到的就是
        // 「切歌 / 混音过来偶尔没有歌词」。这里按新代数补一次。
        lyricsTask?.cancel()
        if lyrics?.isEmpty != false {
            lyricsPhase = .loading
            lyricsTask = Task { await loadLyrics(for: track, generation: recovery) }
        }
        Task {
            if let lease = await acquireOfflineLease(for: track, generation: recovery, anyQuality: true) {
                await playOfflineFile(lease, for: track, generation: recovery, resumeAt: position)
                return
            }
            guard recovery == resolveGeneration else { return }
            unavailableOffline(track, generation: recovery, autoAdvance: currentWasAdvanced && position < 0.5)
        }
    }

    private func releaseOfflineLease() {
        guard let lease = offlinePlaybackLease else { return }
        offlinePlaybackLease = nil
        Task { try? await OfflineStore.shared.release(lease) }
    }

    private func unavailableOffline(_ track: Track, generation: Int, autoAdvance: Bool? = nil) {
        guard generation == resolveGeneration else { return }
        if autoAdvance ?? currentWasAdvanced {
            advanceOffline(initialSkipped: 1, excludingFailedCurrent: true)
            return
        }
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        isPlaying = false
        isBuffering = false
        offlineIssue = .init(kind: .missingTrack, trackName: track.name)
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
    }

    func playNextAvailableOffline() {
        offlineIssue = nil
        advanceOffline()
    }

    /// Walks the upcoming list for the first song that is on this device.
    private func advanceOffline(initialSkipped: Int = 0, excludingFailedCurrent: Bool = false) {
        offlineScan?.cancel()
        let requestID = UUID()
        offlineScanID = requestID
        resolveGeneration += 1
        let generation = resolveGeneration
        let scope = offlineAccountScope
        var candidates = nextCandidates()
        if excludingFailedCurrent { candidates.removeAll { $0.origin == .queue(currentIndex) } }
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        isPlaying = false
        offlineScan = Task { [weak self] in
            guard let self, !Task.isCancelled, self.offlineScanID == requestID else { return }
            let selected = try? await OfflineQueueSelector.firstAvailable(candidates, scope: scope,
                quality: SettingsManager.shared.audioQuality.rawValue, store: .shared,
                isCached: { await self.isCachedForOffline($0) })
            guard !Task.isCancelled, self.offlineScanID == requestID, self.resolveGeneration == generation,
                  self.offlineAccountScope == scope else {
                if let lease = selected?.lease { try? await OfflineStore.shared.release(lease) }
                return
            }
            self.offlineScan = nil
            guard let selected else {
                self.pendingAutoAdvance = false
                self.offlineIssue = .init(kind: .emptyQueue, trackName: nil)
                self.isBuffering = false
                NowPlayingManager.shared.updateElapsed(self.progress, rate: 0)
                return
            }
            // The queue may have been edited while the scan ran.
            guard self.stillHolds(selected.candidate) else {
                if let lease = selected.lease { try? await OfflineStore.shared.release(lease) }
                self.advanceOffline(initialSkipped: initialSkipped, excludingFailedCurrent: excludingFailedCurrent)
                return
            }
            switch selected.candidate.origin {
            case .inserted(let index): self.playNextList.removeSubrange(0...index)
            case .queue(let index):
                if !self.playNextList.isEmpty { self.playNextList.removeAll() }
                self.currentIndex = index
            case .fm(let index): self.fmUpcoming.removeSubrange(0...index)
            }
            let skipped = initialSkipped + selected.skipped
            self.pendingAutoAdvance = true
            self.startPlaying(selected.candidate.track, localLease: selected.lease)
            if skipped > 0 { ToastCenter.shared.show(String(localized: "已跳过 \(skipped) 首未下载歌曲")) }
        }
    }

    /// Whether the song cache can play the track without the network.
    private func isCachedForOffline(_ trackID: Int) async -> Bool {
        guard SettingsManager.shared.enableAudioCache else { return false }
        let allowsUnblock = SettingsManager.shared.canResolveUnblockedTracks
        return (try? await AudioCache.shared.fallbackEntry(for: trackID, allowsUnblock: allowsUnblock)) != nil
    }

    private func stillHolds(_ candidate: PlaybackQueueCandidate) -> Bool {
        switch candidate.origin {
        case .inserted(let index): return playNextList.indices.contains(index) && playNextList[index].id == candidate.track.id
        case .queue(let index): return activeQueue.indices.contains(index) && activeQueue[index].id == candidate.track.id
        case .fm(let index): return fmUpcoming.indices.contains(index) && fmUpcoming[index].id == candidate.track.id
        }
    }

    /// Downloads belong to one account. Audio leased under the previous
    /// account stops, and the offline queue scan starts over.
    func activateAccount(scope: String?) {
        guard offlineActivatedScope != scope else { return }
        offlineActivatedScope = scope
        offlineScan?.cancel()
        offlineScan = nil
        offlineScanID = UUID()
        offlineIssue = nil
        scheduleUpdatePrefetch()
        guard offlinePlaybackLease != nil else { return }
        resolveGeneration += 1
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        isPlaying = false
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
    }

    // MARK: - Scrobble

    private func scrobbleStartIfNeeded() {
        guard let track = currentTrack, !startScrobbled else { return }
        startScrobbled = true
        let trackID = track.id
        let sourceID = source.sourceID
        Task.detached {
            await MusicAPI.scrobbleStart(trackID: trackID, sourceID: sourceID)
        }
    }

    private func scrobbleIfNeeded(completed: Bool) {
        guard let track = currentTrack, !scrobbled, progress > 1 else { return }
        scrobbled = true
        let seconds = completed ? Int(duration) : Int(progress)
        let sourceID = source.sourceID
        Task.detached {
            await MusicAPI.scrobbleFinish(trackID: track.id, sourceID: sourceID, seconds: seconds)
        }
    }

    // MARK: - Shuffle helpers

    private func reshuffle(keeping first: Track) {
        var rest = queue
        if let index = rest.firstIndex(where: { $0.id == first.id }) { rest.remove(at: index) }
        rest.shuffle()
        shuffledQueue = [first] + rest
    }

    // MARK: - Persistence

    private static let recentContextsLimit = 6

    private func recordRecent(_ context: PlayContext) {
        recentContexts.removeAll { $0 == context }
        recentContexts.insert(context, at: 0)
        if recentContexts.count > Self.recentContextsLimit {
            recentContexts.removeLast(recentContexts.count - Self.recentContextsLimit)
        }
    }

    /// Reloads a place from the recents list and starts playing it again.
    func play(context: PlayContext) {
        // Personal FM is a stream, not a fixed list — restart it in place.
        guard context.kind != .fm else { return startFM() }
        Task {
            do {
                guard let resolved = try await resolve(context) else { return }
                play(tracks: resolved.tracks, source: resolved.source, context: context)
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    func resolve(_ context: PlayContext) async throws -> (tracks: [Track], source: PlaySource)? {
        try await OfflineContextResolver.resolve(context, offline: usesOfflineQueue) { try await resolveOnline(context) }
    }

    private func resolveOnline(_ context: PlayContext) async throws -> (tracks: [Track], source: PlaySource)? {
        switch context.kind {
        case .fm:
            return nil
        case .album:
            return (try await MusicAPI.album(id: context.id).songs, .album(context.id))
        case .artist:
            return (try await MusicAPI.artist(id: context.id).hotSongs, .artist(context.id))
        case .daily:
            return (try await MusicAPI.dailyRecommendSongs(), .daily)
        case .cloud:
            let items = try await MusicAPI.cloudSongs().data ?? []
            let songs = items.compactMap { $0.simpleSong?.markedAsCloud() }
            return (songs, .cloud)
        case .recents:
            guard AccountStore.shared.isLoggedIn else { return nil }
            return (try await MusicAPI.recentSongs().map(\.song), .none)
        case .heartbeat:
            // Regenerated from a fresh seed, the same way the Home card does it.
            guard let liked = AccountStore.shared.likedSongsPlaylist,
                  let seed = AccountStore.shared.likedTrackIDs.randomElement() else { return nil }
            let tracks = try await MusicAPI.intelligenceList(songID: seed, playlistID: liked.id)
            return (tracks, .playlist(liked.id))
        case .playlist:
            let response = try await MusicAPI.playlistDetail(id: context.id)
            var tracks = response.playlist.tracks
            // /v6/playlist/detail only carries the first page of tracks.
            let remaining = response.playlist.trackIds.map(\.id).dropFirst(tracks.count)
            for chunk in stride(from: 0, to: remaining.count, by: 500)
                .map({ Array(remaining.dropFirst($0).prefix(500)) }) {
                guard let more = try? await MusicAPI.songDetails(ids: chunk) else { break }
                tracks += more.songs
            }
            return (tracks, .playlist(context.id))
        }
    }

    var playbackSession: PlaybackSession? {
        guard let currentTrack else { return nil }
        return PlaybackSession(accountID: playbackAccountID, queue: queue, orderedQueue: activeQueue,
                               currentIndex: currentIndex, currentTrack: currentTrack, playNext: playNextList,
                               source: source, repeatMode: repeatMode.rawValue, shuffled: shuffleEnabled,
                               automaticOrder: false, isFM: isFMMode, progress: progress)
    }

    func resume(_ session: PlaybackSession) throws {
        let accountID = AccountStore.shared.authenticatedAccountID
        try session.validateAccess(accountID: accountID)
        scrobbleIfNeeded(completed: false)
        pause()
        applyPlaybackSession(session)
        startPlaying(session.currentTrack, resumeAt: session.progress)
    }

    private func applyPlaybackSession(_ session: PlaybackSession) {
        // Materialize a Mac AutoMix order on iOS, which has no AutoMix engine.
        queue = session.automaticOrder ? session.orderedQueue : session.queue
        shuffledQueue = session.shuffled ? session.orderedQueue : []
        shuffleEnabled = session.shuffled
        currentIndex = session.currentIndex
        currentTrack = session.currentTrack
        playbackAccountID = session.accountID
        playNextList = session.playNext
        source = session.source
        if let mode = RepeatMode(rawValue: session.repeatMode) { repeatMode = mode }
        isFMMode = session.isFM
        fmUpcoming = []
        progress = session.progress
        duration = session.currentTrack.duration
        scrobbled = true
    }

    func checkpointPlayback() { persistState() }

    func suspendForAccountChange() {
        resolveGeneration += 1
        scrobbled = true
        pause()
        pendingAudioResourceLoader?.cancel()
        pendingAudioResourceLoader = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
    }

    private func persistState() {
        lastPlaybackCheckpoint = .now
        let state = PlaybackState(session: playbackSession, recentContexts: recentContexts)
        PlaybackStateStorage.save(state, to: Self.stateFileURL)
    }

    private func restoreState() {
        guard let data = try? Data(contentsOf: Self.stateFileURL),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: data)
        else { return }
        // Recents outlive the queue: restore them before bailing out on an
        // empty queue, or the next played track persists an empty list over
        // them and the Dock menu loses its history for good.
        recentContexts = Array((state.recentContexts ?? []).prefix(Self.recentContextsLimit))
        if let session = state.session {
            do {
                try session.validate()
                applyPlaybackSession(session)
                NowPlayingManager.shared.updateMetadata(for: session.currentTrack, duration: duration)
                // Nothing plays until the user resumes, so load the lyrics
                // now or the now-playing page waits on them until then.
                let generation = resolveGeneration
                lyricsTask?.cancel()
                lyricsTask = Task {
                    await loadLyrics(for: session.currentTrack, generation: generation)
                }
                // 启动续播：队列与歌曲已经恢复，重新向音源要一次全新的
                // 播放地址（旧直链几乎肯定过期），从上次的位置接着放。
                if SettingsManager.shared.autoPlayOnLaunch {
                    startPlaying(session.currentTrack, resumeAt: session.progress)
                }
            } catch { ToastCenter.shared.show(error.localizedDescription) }
            return
        }
        guard let legacy = state.legacy, !legacy.queue.isEmpty else { return }
        queue = legacy.queue
        shuffleEnabled = legacy.shuffle
        if shuffleEnabled {
            shuffledQueue = queue.shuffled()
        }
        if let id = legacy.currentID,
           let idx = activeQueue.firstIndex(where: { $0.id == id }) {
            currentIndex = idx
            currentTrack = activeQueue[idx]
            duration = activeQueue[idx].duration
            NowPlayingManager.shared.updateMetadata(for: activeQueue[idx], duration: duration)
            lyricsTask?.cancel()
            lyricsTask = Task {
                await loadLyrics(for: activeQueue[idx], generation: resolveGeneration)
            }
        }
    }

    private static var stateFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kumone", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("player-state.json")
    }
}
/// 一次性的 continuation 闸门：`resume` 只会生效一次。
///
/// 用于「软超时」——定时器和真实结果可能同时到达，而 Swift 的
/// CheckedContinuation 被 resume 两次会直接崩溃。
private final class OnceContinuation<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func resume(_ continuation: CheckedContinuation<Value, Never>, with value: Value) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.resume(returning: value)
    }
}

// MARK: - AutoMix（上游 0.4.x iOS 双 deck 引擎移植）

@MainActor
extension PlayerService: AutoMixPlaybackHost {
    private func autoMixKey(for track: Track, url: URL,
                            level: String?, unblock: String?) -> EngineAudioCache.Key {
        let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension.lowercased()
        return EngineAudioCache.Key(
            trackID: track.id,
            level: level ?? SettingsManager.shared.audioQuality.rawValue,
            source: unblock.map { "unblock:\($0)" } ?? Upstream.tag,
            fileExtension: ext)
    }

    /// 跟随设置：开/关智能混音时在两套播放器之间交接当前歌曲。
    private func observeAutoMixSettings() {
        let settings = SettingsManager.shared
        settings.$automixEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleBackendModeChange(toEngine: SettingsManager.shared.automixEnabled)
            }
            .store(in: &autoMixObservations)
        settings.$automixTransitionsEnabled.map { _ in }
            .merge(with: settings.$loudnessCompensationEnabled.map { _ in })
            .merge(with: settings.$autoMixAlways.map { _ in })
            .merge(with: settings.$autoMixLeadSeconds.map { _ in })
            .dropFirst(4)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.autoMixBackend?.settingsDidChange() }
            .store(in: &autoMixObservations)
    }

    private func makeAutoMixBackendIfNeeded() -> AutoMixPlaybackBackend {
        if let backend = autoMixBackend { return backend }
        let backend = AutoMixPlaybackBackend(host: self)
        backend.volume = volume
        autoMixBackend = backend
        return backend
    }

    /// 切换引擎：把当前歌在原位置交给另一套播放器，暂停/播放状态保持。
    private func handleBackendModeChange(toEngine: Bool) {
        guard toEngine != usesAutoMixEngine else { return }
        let track = currentTrack
        let wasPlaying = isPlaying
        let position = max(0, livePlaybackTime)
        resolveGeneration += 1
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        if !toEngine { autoMixBackend?.suspend() }
        usesAutoMixEngine = toEngine
        if toEngine { _ = makeAutoMixBackendIfNeeded() }
        if let track, wasPlaying {
            startPlaying(track, resumeAt: duration > 1 ? min(position, duration - 1) : position)
        } else {
            progress = position
            isPlaying = false
            isBuffering = false
            AudioSpectrum.shared.reset()
            NowPlayingManager.shared.updateElapsed(position, rate: 0)
        }
    }

    /// `installResolvedAsset` 的 AutoMix 分支：把已经解析好的文件/直链交给双 deck。
    private func installOnAutoMix(_ asset: AVURLAsset, for track: Track, generation: Int,
                                  durationMS: Int?, remoteURL: URL?, cacheLease: UUID?,
                                  offlineLease: OfflinePlaybackLease?,
                                  resumeAt: TimeInterval) async -> ResolvedURLLoadResult {
        guard generation == resolveGeneration else { return .superseded }
        let url = asset.url
        let source = AutoMixTrackSource(
            location: url.isFileURL ? .file(url) : .stream(url),
            key: isTrial ? nil : autoMixKey(for: track, url: url,
                                            level: servedQuality, unblock: unblockSource),
            durationHint: durationMS.map { TimeInterval($0) / 1000 })
        autoMixRemoteURL = url.isFileURL ? nil : url
        autoMixDurationMS = durationMS

        let previousCacheLease = audioCacheLease
        let previousOfflineLease = offlinePlaybackLease
        audioCacheLease = cacheLease
        offlinePlaybackLease = offlineLease
        if let previousCacheLease, previousCacheLease != cacheLease {
            releaseAudioCacheLease(previousCacheLease)
        }
        if let previousOfflineLease, previousOfflineLease.token != offlineLease?.token {
            Task { try? await OfflineStore.shared.release(previousOfflineLease) }
        }

        let backend = makeAutoMixBackendIfNeeded()
        let result = await backend.load(track, source: source, resumeAt: resumeAt, play: isPlaying)
        guard generation == resolveGeneration else { return .superseded }
        switch result {
        case .loaded(let length):
            consecutiveFailures = 0
            if let length, length > 0 {
                duration = length
                NowPlayingManager.shared.updateMetadata(for: track, duration: length)
                NowPlayingManager.shared.updateElapsed(resumeAt, rate: isPlaying ? 1 : 0)
            }
            if isPlaying { scrobbleStartIfNeeded() }
            return .loaded
        case .superseded:
            return .superseded
        case .failed(let reason):
            print("AutoMix load failed: \(reason)")
            Task { @MainActor [weak self] in
                self?.autoMixSourceFailed(track: track, generation: generation,
                                          remoteURL: remoteURL)
            }
            return .loaded
        }
    }

    private func autoMixSourceFailed(track: Track, generation: Int, remoteURL: URL?) {
        guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
        handleItemFailure(track: track, generation: generation, remoteURL: remoteURL,
                          durationMS: autoMixDurationMS, error: nil)
    }

    private func releaseRetiringLeases() {
        if let lease = retiringCacheLease {
            retiringCacheLease = nil
            releaseAudioCacheLease(lease)
        }
        if let lease = retiringOfflineLease {
            retiringOfflineLease = nil
            Task { try? await OfflineStore.shared.release(lease) }
        }
    }

    // MARK: AutoMixPlaybackHost

    func autoMixNextTarget() -> Track? {
        guard !isTrial, repeatMode != .one else { return nil }
        if isFMMode { return fmUpcoming.first }
        if let next = playNextList.first { return next }
        guard !activeQueue.isEmpty, currentIndex >= 0 else { return nil }
        let index = currentIndex + 1
        if index < activeQueue.count { return activeQueue[index] }
        return repeatMode == .all ? activeQueue.first : nil
    }

    func autoMixMayHandOver() -> Bool {
        sleepTimer.state != .endOfCurrentTrack
    }

    /// 下一首的来源：下载副本优先，其次是 LX 直链。云盘和离线队列不预取。
    func autoMixPrepare(_ track: Track) async -> AutoMixPreparedTrack? {
        let generation = resolveGeneration
        if let lease = await offlineLeaseWithDeadline(
            for: track, generation: generation, reusing: nil) {
            let level = lease.descriptor.identity.quality
            return AutoMixPreparedTrack(
                track: track,
                source: .init(location: .file(lease.url),
                              key: autoMixKey(for: track, url: lease.url,
                                              level: level, unblock: nil),
                              durationHint: lease.descriptor.duration),
                level: level, unblockSource: nil, cacheLease: nil, offlineLease: lease)
        }
        guard !usesOfflineQueue, !track.isCloud else { return nil }
        LxScriptStore.shared.load()
        guard LxPlaybackService.shared.hasEnabledScript else { return nil }
        guard let lx = await LxPlaybackService.shared.resolveURL(
            for: track, silent: true) else { return nil }
        let unblock: String?
        switch lx.platform {
        case "tx": unblock = "\(lx.scriptName) · QQ"
        case "kw", "kg": unblock = "\(lx.scriptName) · 酷狗"
        default: unblock = nil
        }
        return AutoMixPreparedTrack(
            track: track,
            source: .init(location: .stream(lx.url),
                          key: autoMixKey(for: track, url: lx.url,
                                          level: lx.quality, unblock: unblock),
                          durationHint: TimeInterval(track.durationMS) / 1000),
            level: lx.quality, unblockSource: unblock, cacheLease: nil, offlineLease: nil)
    }

    func autoMixLyrics(for track: Track) async -> String? { nil }

    func autoMixDiscard(_ prepared: AutoMixPreparedTrack) {
        if let lease = prepared.cacheLease { releaseAudioCacheLease(lease) }
        if let lease = prepared.offlineLease {
            Task { try? await OfflineStore.shared.release(lease) }
        }
    }

    func autoMixDidHandOver(to prepared: AutoMixPreparedTrack,
                            position: TimeInterval, duration length: TimeInterval) {
        let next = prepared.track
        lastAutoMixHandoverAt = .now
        releaseRetiringLeases()
        retiringCacheLease = audioCacheLease
        retiringOfflineLease = offlinePlaybackLease
        audioCacheLease = prepared.cacheLease
        offlinePlaybackLease = prepared.offlineLease
        autoMixRemoteURL = nil
        autoMixDurationMS = nil

        currentWasAdvanced = true
        pendingAutoAdvance = false
        scrobbleIfNeeded(completed: true)
        if isFMMode {
            if fmUpcoming.first?.id == next.id { fmUpcoming.removeFirst() }
        } else if playNextList.first?.id == next.id {
            playNextList.removeFirst()
        } else {
            var index = currentIndex + 1
            if index >= activeQueue.count { index = 0 }
            if index < activeQueue.count, activeQueue[index].id == next.id {
                currentIndex = index
            } else if let found = activeQueue.firstIndex(where: { $0.id == next.id }) {
                currentIndex = found
            }
        }

        lyricsTrackID = nil
        currentTrack = next
        PlaybackCacheCatalog.shared.note(next)
        playbackAccountID = AccountStore.shared.profile?.userId
        servedQuality = prepared.level
        unblockSource = prepared.unblockSource
        currentUnblockSourceID = nil
        attemptedUnblockSources.removeAll()
        isTrial = false
        isBuffering = false
        consecutiveFailures = 0
        isPlaying = true
        progress = position
        duration = length
        lyricsTrackID = nil
        lyrics = nil
        lyricsPhase = .loading
        lyricOrigin = nil
        lyricTTML = nil
        ttmlTask?.cancel()
        lyricsCursor.activeIndex = nil
        scrobbled = false
        startScrobbled = false
        resolveGeneration += 1
        let generation = resolveGeneration
        NowPlayingManager.shared.updateMetadata(for: next, duration: length)
        NowPlayingManager.shared.updateElapsed(position, rate: 1)
        persistState()
        scrobbleStartIfNeeded()
        lyricsTask?.cancel()
        lyricsTask = Task { await loadLyrics(for: next, generation: generation) }
        scheduleLyricPreload()
    }

    func autoMixHandOverDidComplete() { releaseRetiringLeases() }

    func autoMixCurrentFileDidLand(_ url: URL) {}

    func autoMixCurrentDidFinish() {
        advanceToNext(userInitiated: false)
    }

    func autoMixBufferingChanged(_ buffering: Bool) {
        isBuffering = buffering
    }

    func autoMixCurrentDidFail(_ error: Error) {
        guard let track = currentTrack else { return }
        handleItemFailure(track: track, generation: resolveGeneration,
                          remoteURL: autoMixRemoteURL, durationMS: autoMixDurationMS,
                          error: error)
    }

    func autoMixTick(position: TimeInterval) {
        guard position.isFinite else { return }
        // 交接刚完成：引擎可能还在报上一首的位置（比新曲还长）。
        // 这种采样一发布，进度条会跳到结尾、新歌歌词也会定位到最后
        // 一句，等真实位置追上来再跳回去。窗口内直接丢弃。
        if let handoverAt = lastAutoMixHandoverAt,
           handoverAt.duration(to: .now) < .seconds(2),
           duration > 1, position > duration + 1 {
            return
        }
        // 和 AVPlayer 路径同一个 seek 落定窗口。拖动进度条 / 点歌词之后，
        // 引擎在队列里还没吃进 seek，位置会先报回旧值——直接发布的话
        // 进度条会弹回去，歌词还会把逐字倒带重扫一遍（一卡一卡的原因）。
        // 双 deck 引擎的 seek 走缓存/解码队列，比 AVPlayer 慢，窗口放宽；
        // 但向后偏差超过 0.35 秒一律不放行，歌词不能看到回拨。
        if lastSeekAt.duration(to: .now) < .seconds(3) {
            if position < lastSeekTarget - 0.35 { return }
            if abs(position - lastSeekTarget) > 1.5 { return }
        }
        // 引擎报的是「已经渲染」的位置：比耳朵听到的声音早一个链路 +
        // 输出呈现延迟。进度条、锁屏和歌词（点击后的 2 秒窗口读的就是
        // `progress`）都读这里发布的值，不扣掉就会跑在人声前面。
        let lead = autoMixBackend?.audibleLead ?? 0
        let audible = max(0, position - lead)
        updateLyricsCursor(at: audible)
        // 和 AVPlayer 路径同一个发布节奏（0.45 秒）。0.2 秒一次会让整棵
        // 播放页每拍重建一次，智能混音开着时歌词逐字就会明显掉帧。
        if abs(audible - progress) > 0.45 {
            progress = audible
            NowPlayingManager.shared.updateElapsed(audible, rate: isPlaying ? 1 : 0)
        }
        // 分析结果可能晚于交接才回来。只有真的变了才发布，避免每拍刷播放页。
        let grid = autoMixBackend?.currentBeatGrid ?? []
        if grid != beatGrid { beatGrid = grid }
    }

    func autoMixTransitioningChanged(_ transitioning: Bool) {
        autoMixTransitioning = transitioning
    }

    func autoMixListedAdjacent(_ outgoing: Track, _ incoming: Track) -> Bool {
        guard let index = activeQueue.firstIndex(where: { $0.id == outgoing.id }) else {
            return false
        }
        let next = index + 1
        if next < activeQueue.count { return activeQueue[next].id == incoming.id }
        return repeatMode == .all && activeQueue.first?.id == incoming.id
    }
}

#endif
