import SwiftUI
import Security

enum AudioQuality: String, CaseIterable, Identifiable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return "Hi-Res"
        }
    }

    var badge: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return String(localized: "高解析")
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case auto, light, dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 歌词组件版本：新版 Metal 渲染 / 旧版 CoreAnimation 渲染。
public enum LyricsEngine: String, CaseIterable, Identifiable {
    case modern
    case legacy

    public var id: String { rawValue }

    var displayName: String {
        switch self {
        case .modern: return String(localized: "Metal 新版")
        case .legacy: return String(localized: "Metal 旧版本")
        }
    }
}

/// 流动光影背景上「重拍暗角」的程度。默认中档，对应加入档位之前的效果。
public enum BeatVignetteIntensity: String, CaseIterable, Identifiable {
    case low
    case medium
    case high

    public var id: String { rawValue }

    var displayName: String {
        switch self {
        case .low: return String(localized: "弱")
        case .medium: return String(localized: "中")
        case .high: return String(localized: "强")
        }
    }

    /// 暗角底子与脉冲幅度共用的倍率；中档为 1，保持原来的观感。
    var scale: Double {
        switch self {
        case .low: return 0.6
        case .medium: return 1.0
        case .high: return 1.5
        }
    }
}

/// What to show above Japanese lyrics.
enum LyricsAnnotation: String, CaseIterable, Identifiable {
    case off
    case romaji
    case furigana

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return String(localized: "关闭")
        case .romaji: return String(localized: "罗马音")
        case .furigana: return String(localized: "汉字读音")
        }
    }
}

public enum NowPlayingMode: String, CaseIterable, Identifiable {
    case vinyl
    case classic
    case immersive
    case minimal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vinyl: return String(localized: "黑胶模式")
        case .classic: return String(localized: "经典模式")
        case .immersive: return String(localized: "沉浸模式")
        case .minimal: return String(localized: "简洁模式")
        }
    }
}

/// Layout used by the full-width now-playing page — iPhone landscape and
/// iPad — where `NowPlayingMode`'s compact layouts no longer apply. Kept
/// separate so a phone in portrait can stay on 黑胶 while landscape opens on
/// a lyrics-first page.
public enum LandscapeNowPlayingStyle: String, CaseIterable, Identifiable {
    /// Artwork and transport on the left, lyrics on the right (the original
    /// full-width page).
    case classic
    /// Lyrics fill the page, with a small header and a floating transport
    /// capsule at the bottom.
    case immersive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return String(localized: "经典双栏")
        case .immersive: return String(localized: "沉浸歌词")
        }
    }
}

@MainActor
final class SettingsManager: ObservableObject {
    static let shared = SettingsManager()

    /// Internal rather than private: `AudioCache` reads its own limit straight
    /// from `UserDefaults` before any settings object exists, and must spell
    /// the key the same way.
    enum Keys {
        static let quality = "settings.audioQuality"
        static let downloadQuality = "settings.downloadQuality"
        static let appearance = "settings.appearance"
        static let playerBackgroundStyle = "settings.playerBackgroundStyle"
        static let showBeatVignette = "settings.showBeatVignette"
        static let beatVignetteIntensity = "settings.beatVignetteIntensity"
        static let nowPlayingMode = "settings.nowPlayingMode"
        static let landscapeNowPlayingStyle = "settings.landscapeNowPlayingStyle"
        static let openAlbumOnArtworkClick = "settings.openAlbumOnArtworkClick"
        static let showTranslation = "settings.showLyricsTranslation"
        static let showRomaji = "settings.showLyricsRomaji"  // migrated to `annotation`
        static let annotation = "settings.lyricsAnnotation"
        static let verbatimLyrics = "settings.verbatimLyrics"
        static let smartLyricMatching = "settings.smartLyricMatching"
        static let onlineTTMLLyrics = "settings.onlineTTMLLyrics"
        static let appleTTMLLyrics = "settings.appleTTMLLyrics"
        static let appleTTMLSourceName = "settings.appleTTMLSourceName"
        static let appleTTMLAPIOrigin = "settings.appleTTMLAPIOrigin"
        static let mergeAppleTTMLTranslation = "settings.mergeAppleTTMLTranslation"
        static let autoHideImmersiveControls = "settings.autoHideImmersiveControls"
        static let showsChromeWakeHint = "settings.showsChromeWakeHint"
        static let preferVerbatimLyrics = "settings.preferVerbatimLyrics"
        static let lyricSourceOrder = "settings.lyricSourceOrder"
        static let showsLyricSource = "settings.showsLyricSource"
        static let lyricsFontSize = "settings.lyricsFontSize"
        static let lyricsFontWeight = "settings.lyricsFontWeight"
        static let lyricsFocusPosition = "settings.lyricsFocusPosition"
        static let animatedArtwork = "settings.animatedArtwork"
        static let autoCheckLxUpdates = "settings.autoCheckLxUpdates"
        static let duetLeftInset = "settings.lyricsDuetLeftInset"
        static let lyricsEngine = "settings.lyricsEngine"
        static let immersiveControlsOffset = "settings.immersiveControlsOffset"
        static let immersiveArtworkOffset = "settings.immersiveArtworkOffset"
        static let portraitLyricsOffset = "settings.portraitLyricsOffset"
        static let autoPlayOnLaunch = "settings.autoPlayOnLaunch"
        static let showsVipBadge = "settings.showsVipBadge"
        static let volume = "settings.volume"
        static let fmMode = "settings.fmMode"
        static let autoCheckUpdates = "settings.autoCheckUpdates"
        static let desktopLyrics = "settings.showDesktopLyrics"
        static let automix = "settings.automixEnabled"
        static let automixTransitions = "settings.automixTransitions"
        static let automixOrder = "settings.automixOrder"
        static let automixStems = "settings.automixStems"
        static let loudnessCompensation = "settings.loudnessCompensation"
        static let autoMixLead = "settings.autoMixLeadSeconds"
        static let autoMixAlways = "settings.autoMixAlways"
        static let audioCacheLimit = "settings.audioCacheLimit"
        #if os(macOS)
        static let menuBarPlayer = "settings.showMenuBarPlayer"
        static let outputDevice = "settings.outputDeviceUID"
        #endif
        static let desktopLyricsCentered = "settings.desktopLyricsCentered"
        static let mainWindowAmbientBackground = "settings.showMainWindowAmbientBackground"
        static let mainWindowAmbientBackgroundIntensity = "settings.mainWindowAmbientBackgroundIntensity"
        static let enableAudioCache = "settings.enableAudioCache"
        static let preloadsNextTrack = "settings.preloadsNextTrack"
        static let audioCacheSizeMB = "settings.audioCacheSizeMB"
        static let audioCacheAutomatic = "settings.audioCacheAutomatic"
        #if os(iOS)
        static let soundEffectPreset = "settings.soundEffectPreset"
        static let customEqualizerGains = "settings.customEqualizerGains"
        #endif
    }

    @Published var audioQuality: AudioQuality {
        didSet { UserDefaults.standard.set(audioQuality.rawValue, forKey: Keys.quality) }
    }

    /// 下载音质。nil = 跟随播放音质（默认）。
    ///
    /// 下载和播放走同一条音源链（先 LX 脚本、拿不到才官方），所以这里只
    /// 决定向链上下发的档位；LX 按 `LxPlaybackService.lxQuality(from:)` 折算，
    /// 高解析这类脚本给不了的档位会由取链层自然回退。
    @Published var downloadQuality: AudioQuality? {
        didSet {
            UserDefaults.standard.set(downloadQuality?.rawValue, forKey: Keys.downloadQuality)
        }
    }

    /// 下载实际使用的档位。
    var effectiveDownloadQuality: AudioQuality { downloadQuality ?? audioQuality }

    static let audioCacheSizeRangeMB = 100...10_000
    static let audioCacheSizeStepMB = 100

    /// Use locally stored audio files before resolving a remote source and
    /// retain completed remote playback for future requests.
    @Published var enableAudioCache: Bool {
        didSet { UserDefaults.standard.set(enableAudioCache, forKey: Keys.enableAudioCache) }
    }

    /// 播到第 10 秒就把下一首的音频抓进缓存，第 15 秒再把下一首的歌词取回来，
    /// 这样切歌时不用等。关掉之后还是一样会缓存，只是不再提前。
    @Published var preloadsNextTrack: Bool {
        didSet { UserDefaults.standard.set(preloadsNextTrack, forKey: Keys.preloadsNextTrack) }
    }

    /// Size the song cache from the device's free space instead of
    /// `audioCacheSizeMB`; see `AutomaticCacheLimit`.
    @Published var audioCacheAutomatic: Bool {
        didSet { UserDefaults.standard.set(audioCacheAutomatic, forKey: Keys.audioCacheAutomatic) }
    }

    static func normalizedAudioCacheSizeMB(_ value: Int) -> Int {
        let boundedValue = min(
            max(value, audioCacheSizeRangeMB.lowerBound),
            audioCacheSizeRangeMB.upperBound
        )
        let distanceFromLowerBound = boundedValue - audioCacheSizeRangeMB.lowerBound
        return audioCacheSizeRangeMB.lowerBound
            + Int((Double(distanceFromLowerBound) / Double(audioCacheSizeStepMB)).rounded())
                * audioCacheSizeStepMB
    }

    @Published var audioCacheSizeMB: Int {
        didSet {
            let normalizedValue = Self.normalizedAudioCacheSizeMB(audioCacheSizeMB)
            guard normalizedValue == audioCacheSizeMB else {
                audioCacheSizeMB = normalizedValue
                return
            }
            UserDefaults.standard.set(audioCacheSizeMB, forKey: Keys.audioCacheSizeMB)
        }
    }

    @Published var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    @Published var playerBackgroundStyle: PlayerBackgroundStyle {
        didSet {
            UserDefaults.standard.set(
                playerBackgroundStyle.rawValue, forKey: Keys.playerBackgroundStyle
            )
        }
    }

    /// 流动光影背景上的「重拍暗角」：跟着重拍做一次暗角脉冲。默认关闭，
    /// 只有背景选到流动光影时才在设置里出现。
    @Published var showBeatVignette: Bool {
        didSet { UserDefaults.standard.set(showBeatVignette, forKey: Keys.showBeatVignette) }
    }

    /// 「重拍暗角」的档位：弱 / 中 / 强，默认中档。
    @Published var beatVignetteIntensity: BeatVignetteIntensity {
        didSet {
            UserDefaults.standard.set(
                beatVignetteIntensity.rawValue, forKey: Keys.beatVignetteIntensity
            )
        }
    }

    @Published var nowPlayingMode: NowPlayingMode {
        didSet { UserDefaults.standard.set(nowPlayingMode.rawValue, forKey: Keys.nowPlayingMode) }
    }

    @Published var landscapeNowPlayingStyle: LandscapeNowPlayingStyle {
        didSet {
            UserDefaults.standard.set(
                landscapeNowPlayingStyle.rawValue, forKey: Keys.landscapeNowPlayingStyle
            )
        }
    }

    @Published var openAlbumOnArtworkClick: Bool {
        didSet { UserDefaults.standard.set(openAlbumOnArtworkClick, forKey: Keys.openAlbumOnArtworkClick) }
    }

    @Published var showLyricsTranslation: Bool {
        didSet { UserDefaults.standard.set(showLyricsTranslation, forKey: Keys.showTranslation) }
    }

    /// Check for updates on launch. When off, no update sheet appears
    /// automatically; the user can still check manually (#42).
    @Published var autoCheckUpdates: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckUpdates, forKey: Keys.autoCheckUpdates)
            #if os(macOS)
            UpdaterManager.shared.setAutomaticChecks(autoCheckUpdates)
            #endif
        }
    }

    /// Reading shown for Japanese lyrics: a romaji line above, furigana over
    /// the kanji, or nothing.
    @Published var lyricsAnnotation: LyricsAnnotation {
        didSet { UserDefaults.standard.set(lyricsAnnotation.rawValue, forKey: Keys.annotation) }
    }

    /// Karaoke-style word-by-word highlighting, using only the service's own
    /// verbatim (`yrc`) timing. Ordinary `lrc` lines keep whole-line highlighting
    /// — spreading a line's duration across its characters is a guess and drifts
    /// away from the vocal.
    @Published var verbatimLyrics: Bool {
        didSet {
            // 设置项已移除，固定开启：任何来源（旧偏好、同步）写进来的
            // false 都立刻纠正回 true。
            guard !verbatimLyrics else {
                UserDefaults.standard.set(true, forKey: Keys.verbatimLyrics)
                return
            }
            verbatimLyrics = true
        }
    }

    // MARK: - 跨平台歌词匹配

    /// 网易云没有逐字歌词时，去 QQ / 酷狗搜同一首歌并校验版本。
    @Published var smartLyricMatching: Bool {
        didSet { UserDefaults.standard.set(smartLyricMatching, forKey: Keys.smartLyricMatching) }
    }

    /// 沉浸模式竖屏歌词页：5 秒无操作自动收起底部控制栏。
    @Published var autoHideImmersiveControls: Bool {
        didSet {
            UserDefaults.standard.set(
                autoHideImmersiveControls, forKey: Keys.autoHideImmersiveControls)
        }
    }

    /// 控制栏自动收起后，底部是否浮出 3 秒的「轻点显示控制栏」提示。
    /// 关掉只影响提示；底部唤醒区照常可以点。
    @Published var showsChromeWakeHint: Bool {
        didSet {
            UserDefaults.standard.set(
                showsChromeWakeHint, forKey: Keys.showsChromeWakeHint)
        }
    }

    /// 在线 TTML 歌词：平台逐字先上屏，后台再去 AMLL TTML 库取一份
    /// 带声部信息的版本（对唱左右分列、和声独立成行），校验通过才替换。
    /// 关掉只是不再升级，平台那份逐字照常显示。
    @Published var onlineTTMLLyrics: Bool {
        didSet { UserDefaults.standard.set(onlineTTMLLyrics, forKey: Keys.onlineTTMLLyrics) }
    }

    /// 允许请求 Apple Music TTML 歌词。开启后先向 Apple 取词，取不到再按
    /// 平台顺序回落；关掉就完全不发 Apple 请求。
    @Published var appleTTMLLyrics: Bool {
        didSet { UserDefaults.standard.set(appleTTMLLyrics, forKey: Keys.appleTTMLLyrics) }
    }

    /// 导入的聆澜音源名称 + 版本，只用于设置页展示。
    @Published var appleTTMLSourceName: String {
        didSet { UserDefaults.standard.set(appleTTMLSourceName, forKey: Keys.appleTTMLSourceName) }
    }

    /// 从音源文件里读出的聆澜服务端地址。
    @Published var appleTTMLAPIOrigin: String {
        didSet { UserDefaults.standard.set(appleTTMLAPIOrigin, forKey: Keys.appleTTMLAPIOrigin) }
    }

    /// 聆澜卡密。只存本机钥匙串，不进 UserDefaults，也不跟随设置同步。
    @Published var appleTTMLCard: String {
        didSet { AppleTTMLCardStore.save(appleTTMLCard) }
    }

    /// Apple / AMLL TTML 没有翻译时，从网易云 / QQ 的翻译行按时间对齐补进来。
    @Published var mergeAppleTTMLTranslation: Bool {
        didSet {
            UserDefaults.standard.set(
                mergeAppleTTMLTranslation, forKey: Keys.mergeAppleTTMLTranslation)
        }
    }

    /// 有逐字歌词就优先用它，即使它来自来源顺序更靠后的平台。
    @Published var preferVerbatimLyrics: Bool {
        didSet { UserDefaults.standard.set(preferVerbatimLyrics, forKey: Keys.preferVerbatimLyrics) }
    }

    /// 平台优先级，存 rawValue 方便 UserDefaults。
    @Published var lyricSourceOrder: [String] {
        didSet { UserDefaults.standard.set(lyricSourceOrder, forKey: Keys.lyricSourceOrder) }
    }

    /// 歌词页角标显示「当前歌词来自哪个平台」。
    @Published var showsLyricSource: Bool {
        didSet { UserDefaults.standard.set(showsLyricSource, forKey: Keys.showsLyricSource) }
    }

    /// 给歌词解析用的设置快照。
    var lyricMatchOptions: LyricMatchOptions {
        var order = lyricSourceOrder.compactMap(LyricPlatform.init(rawValue:))
        // 缺的平台补在末尾：旧版本存下来的顺序、或将来新增平台都能用。
        // Apple 不进这个顺序，由独立开关控制优先级。
        for platform in LyricPlatform.allCases
        where platform != .appleMusic && platform != .amll && !order.contains(platform) {
            order.append(platform)
        }
        return LyricMatchOptions(
            enabled: smartLyricMatching,
            preferVerbatim: preferVerbatimLyrics,
            platforms: order,
            appleTTML: appleTTMLLyrics,
            amllTTML: onlineTTMLLyrics,
            mergeTranslation: mergeAppleTTMLTranslation,
            appleCard: appleTTMLCard,
            appleAPIOrigin: appleTTMLAPIOrigin.isEmpty
                ? AppleMusicEndpoint.defaultAPIOrigin
                : appleTTMLAPIOrigin)
    }

    // MARK: - 歌词页外观

    static let lyricsFontSizeRange: ClosedRange<Double> = 16...44
    static let lyricsFontWeightRange: ClosedRange<Double> = 0...1
    /// 对唱两列各自的边距（pt）。0 = 贴边，80 = 明显内收。
    static let duetInsetRange: ClosedRange<Double> = 0...80
    /// 沉浸页控制栏的上下位置，单位 pt。负值往上、正值往下，
    /// 0 = 默认贴底。只移动控制栏本身，不改变它的高度或字号。
    /// 上限 56：再往下最下面一排按钮就压到 Home Indicator 上了。
    static let immersiveControlsOffsetRange: ClosedRange<Double> = -90...56
    /// 沉浸页大封面的上下位置，单位 pt。负值往上、正值往下。
    /// 只移动封面本身，歌词小窗和底部控制栏不跟着动。
    static let immersiveArtworkOffsetRange: ClosedRange<Double> = -120...120
    /// 竖屏歌词页整体上下微调，单位 pt。负值往上、正值往下。
    /// 幅度刻意收小：只是让歌词在视口里挪一点，不移出屏幕。
    static let portraitLyricsOffsetRange: ClosedRange<Double> = -36...36
    /// 控制栏的默认位置：比贴底再往下 18pt，按钮不再悬在半空。
    static let immersiveControlsDefaultOffset: Double = 12
    /// 沉浸页大封面的默认位置（正值下移）。
    static let immersiveArtworkDefaultOffset: Double = 16

    /// 歌词页字号（pt）。只作用于整页歌词；大封面下的歌词窗固定 17pt。
    @Published var lyricsFontSize: Double {
        didSet {
            let clamped = min(
                max(lyricsFontSize, Self.lyricsFontSizeRange.lowerBound),
                Self.lyricsFontSizeRange.upperBound
            )
            guard clamped == lyricsFontSize else {
                lyricsFontSize = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.lyricsFontSize)
        }
    }

    /// 播放页大封面用动图短片循环播放。默认关。
    @Published var animatedArtwork: Bool {
        didSet {
            UserDefaults.standard.set(animatedArtwork, forKey: Keys.animatedArtwork)
        }
    }

    /// 每次启动 Kumone 后在后台检查 LX 音源更新。默认关。
    @Published var autoCheckLxUpdates: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckLxUpdates, forKey: Keys.autoCheckLxUpdates)
        }
    }

    /// 正在播放的歌词在整页里的垂直位置（0…1，从顶部算）。
    static let lyricsFocusPositionRange: ClosedRange<Double> = 0.2...0.7

    /// 正在播放的那一行落在屏幕多高的位置（比例）。只作用于沉浸竖屏
    /// 的整页歌词；控制栏收起时会按高度比反算，保持同一绝对位置。
    @Published var lyricsFocusPosition: Double {
        didSet {
            let clamped = min(max(lyricsFocusPosition, Self.lyricsFocusPositionRange.lowerBound),
                              Self.lyricsFocusPositionRange.upperBound)
            guard clamped == lyricsFocusPosition else {
                lyricsFocusPosition = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.lyricsFocusPosition)
        }
    }

    /// 歌词左右内边距（pt）：上游 v1.2 的 `horizontalPadding`，普通歌词与
    /// 对唱两列共用。沿用旧键名，保留用户已存的偏好值。
    @Published var duetLeftInset: Double {
        didSet {
            let clamped = min(max(duetLeftInset, Self.duetInsetRange.lowerBound),
                              Self.duetInsetRange.upperBound)
            guard clamped == duetLeftInset else {
                duetLeftInset = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.duetLeftInset)
        }
    }

    /// 歌词组件版本：新版（Metal）/ 旧版（CoreAnimation）。切换后立即生效。
    @Published var lyricsEngine: LyricsEngine {
        didSet { UserDefaults.standard.set(lyricsEngine.rawValue, forKey: Keys.lyricsEngine) }
    }

    /// 歌词字重，0 = 常规，1 = 最粗（映射到 CSS 权重 400…900）。
    @Published var lyricsFontWeight: Double {
        didSet {
            let clamped = min(
                max(lyricsFontWeight, Self.lyricsFontWeightRange.lowerBound),
                Self.lyricsFontWeightRange.upperBound
            )
            guard clamped == lyricsFontWeight else {
                lyricsFontWeight = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.lyricsFontWeight)
        }
    }

    /// 沉浸页底部控制栏的上下位置。正数往下、负数往上，
    /// 拖动时只移动控制栏，不改变它的大小。
    @Published var immersiveControlsOffset: Double {
        didSet {
            let clamped = min(
                max(immersiveControlsOffset, Self.immersiveControlsOffsetRange.lowerBound),
                Self.immersiveControlsOffsetRange.upperBound
            )
            guard clamped == immersiveControlsOffset else {
                immersiveControlsOffset = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.immersiveControlsOffset)
        }
    }

    /// 沉浸页大封面的上下位置。正数往下、负数往上；只在竖屏大封面
    /// 状态下生效，进入歌词页后由顶部的小封面接管。
    @Published var immersiveArtworkOffset: Double {
        didSet {
            let clamped = min(
                max(immersiveArtworkOffset, Self.immersiveArtworkOffsetRange.lowerBound),
                Self.immersiveArtworkOffsetRange.upperBound
            )
            guard clamped == immersiveArtworkOffset else {
                immersiveArtworkOffset = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.immersiveArtworkOffset)
        }
    }

    /// 竖屏歌词页的上下位置。控制栏收起/展开都按同一个值排版，
    /// 不会因为控制栏显隐再跳一次。
    @Published var portraitLyricsOffset: Double {
        didSet {
            let clamped = min(
                max(portraitLyricsOffset, Self.portraitLyricsOffsetRange.lowerBound),
                Self.portraitLyricsOffsetRange.upperBound
            )
            guard clamped == portraitLyricsOffset else {
                portraitLyricsOffset = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.portraitLyricsOffset)
        }
    }

    /// 启动后自动续播上一次退出时的歌曲与队列，并向音源重新取一次
    /// 播放地址。默认关闭：打开软件就出声对很多人是打扰。
    @Published var autoPlayOnLaunch: Bool {
        didSet { UserDefaults.standard.set(autoPlayOnLaunch, forKey: Keys.autoPlayOnLaunch) }
    }

    /// 全局 VIP 角标开关。只影响「VIP」小角标，不影响歌曲的可播性判断。
    @Published var showsVipBadge: Bool {
        didSet { UserDefaults.standard.set(showsVipBadge, forKey: Keys.showsVipBadge) }
    }

    /// 所有非云盘歌曲都走 LX 音源，灰歌不再需要单独的「解锁」开关。
    /// 保留这个名字给可播性判断用，值恒为 true。
    var canResolveUnblockedTracks: Bool { true }

    /// Floating desktop lyrics window (LyricsX-style).
    @Published var showDesktopLyrics: Bool {
        didSet { UserDefaults.standard.set(showDesktopLyrics, forKey: Keys.desktopLyrics) }
    }
    /// The AutoMix master switch. Off means no per-track analysis at all, and
    /// every sub-setting below is inert. Opt-in: AutoMix costs CPU (analysis),
    /// sometimes network (the order's candidates) and sometimes GPU (stems),
    /// so it does not turn itself on. macOS-only for now (spec §7).
    @Published var automixEnabled: Bool {
        didSet { UserDefaults.standard.set(automixEnabled, forKey: Keys.automix) }
    }

    /// Beat-matched / crossfaded hand-overs between queue tracks. Off still
    /// gives gapless playback, and off is *only* a statement about the seam:
    /// analysis still runs when another sub-setting below wants it.
    @Published var automixTransitionsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(automixTransitionsEnabled,
                                      forKey: Keys.automixTransitions)
        }
    }

    /// The `.autoMix` queue order — reorder the queue by how well the seams
    /// come out. It scores candidates, which means downloading tracks the
    /// listener has not asked for yet, so it is off by default even under an
    /// AutoMix that is on.
    @Published var automixOrderEnabled: Bool {
        didSet { UserDefaults.standard.set(automixOrderEnabled, forKey: Keys.automixOrder) }
    }

    /// Let a hand-over separate stems on the GPU. Real money in heat and
    /// battery, and it needs a model on disk, so it is opt-in on top of
    /// opt-in; without it every gesture plays its whole-mix form.
    @Published var automixStemsEnabled: Bool {
        didSet { UserDefaults.standard.set(automixStemsEnabled, forKey: Keys.automixStems) }
    }

    /// Even out mastering loudness differences between songs, so the next
    /// track does not arrive several dB louder. Needs AutoMix's per-track
    /// analysis, so it is inert while AutoMix is off.
    @Published var loudnessCompensationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(loudnessCompensationEnabled,
                                      forKey: Keys.loudnessCompensation)
        }
    }

    /// 总是混音：无视分析结论和同专辑无缝规则，每一首接歌都做交叉淡入。
    /// 关掉时完全遵守上游的规划（有分析按分析，专辑顺序走无缝）。
    @Published var autoMixAlways: Bool {
        didSet {
            UserDefaults.standard.set(autoMixAlways, forKey: Keys.autoMixAlways)
        }
    }

    /// 混音提前量（秒）：0 = 跟随分析自动决定。>0 时把交叉淡入的起点
    /// 固定在这一秒数之前，方便按自己的听感调「提前多久开始混」。
    /// 只有「总是混音」打开时才生效。
    @Published var autoMixLeadSeconds: Double {
        didSet {
            UserDefaults.standard.set(autoMixLeadSeconds, forKey: Keys.autoMixLead)
        }
    }

    /// 播放缓存（`EngineAudioCache`）的 LRU 上限，单位字节；0 = 不限。
    /// 平台共用：iOS 在「缓存管理」页选，macOS 在设置页选。
    @Published var audioCacheLimit: Int64 {
        didSet {
            UserDefaults.standard.set(audioCacheLimit, forKey: Keys.audioCacheLimit)
            Task { await EngineAudioCache.shared.setLimitBytes(audioCacheLimit) }
        }
    }

    #if os(macOS)

    /// CoreAudio UID of the chosen output device; "" follows the system
    /// default. UID rather than the numeric AudioDeviceID, which is not
    /// stable across launches. Written by `AudioOutputController`.
    @Published var outputDeviceUID: String {
        didSet { UserDefaults.standard.set(outputDeviceUID, forKey: Keys.outputDevice) }
    }
    #endif

    /// Lock the desktop-lyrics capsule to the horizontal centre of the screen
    /// instead of the free-drag position (#48).
    @Published var desktopLyricsCentered: Bool {
        didSet { UserDefaults.standard.set(desktopLyricsCentered, forKey: Keys.desktopLyricsCentered) }
    }

    static let mainWindowAmbientBackgroundIntensityRange = 0.5...1.5

    /// Default song-cache ceiling, shared with `AudioCache` so the two cannot
    /// disagree about what "unset" means.
    nonisolated static let defaultAudioCacheLimit: Int64 = 2_147_483_648  // 2 GB

    /// Artwork-tinted overlay on the main app interface.
    @Published var showMainWindowAmbientBackground: Bool {
        didSet {
            UserDefaults.standard.set(
                showMainWindowAmbientBackground,
                forKey: Keys.mainWindowAmbientBackground
            )
        }
    }

    /// Multiplier applied to the main interface's artwork tint.
    @Published var mainWindowAmbientBackgroundIntensity: Double {
        didSet {
            UserDefaults.standard.set(
                mainWindowAmbientBackgroundIntensity,
                forKey: Keys.mainWindowAmbientBackgroundIntensity
            )
        }
    }

    #if os(iOS)
    @Published var soundEffectPreset: SoundEffectPreset {
        didSet {
            UserDefaults.standard.set(soundEffectPreset.rawValue, forKey: Keys.soundEffectPreset)
            publishSoundEffectParameters()
        }
    }

    @Published private(set) var customEqualizerGains: [Float] {
        didSet {
            let normalized = EqualizerConfiguration(gains: customEqualizerGains).gains
            guard normalized == customEqualizerGains else {
                customEqualizerGains = normalized
                return
            }
            UserDefaults.standard.set(
                normalized.map(Double.init), forKey: Keys.customEqualizerGains)
            if soundEffectPreset == .custom { publishSoundEffectParameters() }
        }
    }

    var customEqualizerConfiguration: EqualizerConfiguration {
        EqualizerConfiguration(gains: customEqualizerGains)
    }

    var isCustomEqualizerEnabled: Bool {
        soundEffectPreset == .custom
    }

    func selectSoundEffect(_ preset: SoundEffectPreset) {
        soundEffectPreset = preset
    }

    func setCustomEqualizerEnabled(_ isEnabled: Bool) {
        if isEnabled {
            soundEffectPreset = .custom
        } else if soundEffectPreset == .custom {
            soundEffectPreset = .original
        }
    }

    func updateCustomEqualizerGain(at index: Int, to value: Float) {
        guard customEqualizerGains.indices.contains(index) else { return }
        var gains = customEqualizerGains
        gains[index] = min(
            max(value, EqualizerConfiguration.gainRange.lowerBound),
            EqualizerConfiguration.gainRange.upperBound)
        customEqualizerGains = gains
        if soundEffectPreset != .custom { soundEffectPreset = .custom }
    }

    func resetCustomEqualizer() {
        customEqualizerGains = EqualizerConfiguration.flat.gains
        if soundEffectPreset != .custom { soundEffectPreset = .custom }
    }

    private func publishSoundEffectParameters() {
        SoundEffectParameterStore.publish(SoundEffectParameters(
            preset: soundEffectPreset,
            custom: customEqualizerConfiguration))
    }
    #endif

    private init() {
        let defaults = UserDefaults.standard
        audioQuality = defaults.string(forKey: Keys.quality).flatMap(AudioQuality.init) ?? .exhigh
        // 没有存过（或存的是空）就跟随播放音质。
        downloadQuality = defaults.string(forKey: Keys.downloadQuality).flatMap(AudioQuality.init)
        // 音频文件缓存的默认值按平台分开。
        //
        // iOS 的播放缓存现在是 `EngineAudioCache`（流式镜像、智能混音预取、
        // 精确拖动都建立在它上面），默认开启；旧的 `AudioCache` 仍然不参与
        // 播放（见 `PlayerServiceIOS.cacheEnabled`）。macOS 沿用原来的判断：
        // 旧缓存出过半截文件、坏条目、清理任务长期占住 actor 的问题，默认关。
        #if os(iOS)
        // iOS 的播放缓存由 `EngineAudioCache` 负责（流式镜像、智能混音预取、
        // 精确拖动都建立在它上面），默认开启；旧的 `AudioCache` 仍然不参与
        // 播放（见 `PlayerServiceIOS.cacheEnabled`）。
        let playbackCacheEnabledByDefault = "settings.playbackCache.enabledByDefault.v1"
        if defaults.bool(forKey: playbackCacheEnabledByDefault) {
            enableAudioCache = defaults.object(forKey: Keys.enableAudioCache) as? Bool ?? true
        } else {
            enableAudioCache = true
            defaults.set(true, forKey: Keys.enableAudioCache)
            defaults.set(true, forKey: playbackCacheEnabledByDefault)
        }
        #else
        let audioCacheDisabled = "settings.audioCache.disabledByDefault.v1"
        if defaults.bool(forKey: audioCacheDisabled) {
            enableAudioCache = defaults.object(forKey: Keys.enableAudioCache) as? Bool ?? false
        } else {
            enableAudioCache = false
            defaults.set(false, forKey: Keys.enableAudioCache)
            defaults.set(true, forKey: audioCacheDisabled)
        }
        #endif
        preloadsNextTrack = defaults.object(forKey: Keys.preloadsNextTrack) as? Bool ?? true
        // A size somebody chose stays chosen; the untouched default becomes automatic.
        audioCacheAutomatic = defaults.object(forKey: Keys.audioCacheAutomatic) as? Bool
            ?? (defaults.object(forKey: Keys.audioCacheSizeMB) as? Int).map { $0 == AudioCache.defaultMaximumSizeMB } ?? true
        let storedAudioCacheSizeMB = defaults.object(forKey: Keys.audioCacheSizeMB) as? Int
            ?? AudioCache.defaultMaximumSizeMB
        let normalizedAudioCacheSizeMB = Self.normalizedAudioCacheSizeMB(storedAudioCacheSizeMB)
        audioCacheSizeMB = normalizedAudioCacheSizeMB
        defaults.set(normalizedAudioCacheSizeMB, forKey: Keys.audioCacheSizeMB)
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init) ?? .auto
        playerBackgroundStyle = defaults.string(forKey: Keys.playerBackgroundStyle)
            .flatMap(PlayerBackgroundStyle.init) ?? .artworkGradient
        showBeatVignette = defaults.object(forKey: Keys.showBeatVignette) as? Bool ?? false
        beatVignetteIntensity = defaults.string(forKey: Keys.beatVignetteIntensity)
            .flatMap(BeatVignetteIntensity.init) ?? .medium
        nowPlayingMode = defaults.string(forKey: Keys.nowPlayingMode).flatMap(NowPlayingMode.init) ?? .immersive
        landscapeNowPlayingStyle = defaults.string(forKey: Keys.landscapeNowPlayingStyle)
            .flatMap(LandscapeNowPlayingStyle.init) ?? .classic
        openAlbumOnArtworkClick = defaults.object(forKey: Keys.openAlbumOnArtworkClick) as? Bool ?? false
        showLyricsTranslation = defaults.object(forKey: Keys.showTranslation) as? Bool ?? true
        // Carry over the old on/off romaji toggle for anyone who had it on.
        lyricsAnnotation = defaults.string(forKey: Keys.annotation).flatMap(LyricsAnnotation.init)
            ?? (defaults.bool(forKey: Keys.showRomaji) ? .romaji : .furigana)
        // 逐字（卡拉OK）已锁死开启，不再读旧偏好里的开关值。
        verbatimLyrics = true
        smartLyricMatching = defaults.object(forKey: Keys.smartLyricMatching) as? Bool ?? true
        onlineTTMLLyrics = defaults.object(forKey: Keys.onlineTTMLLyrics) as? Bool ?? true
        appleTTMLLyrics = defaults.object(forKey: Keys.appleTTMLLyrics) as? Bool ?? false
        appleTTMLSourceName = defaults.string(forKey: Keys.appleTTMLSourceName) ?? ""
        appleTTMLAPIOrigin = defaults.string(forKey: Keys.appleTTMLAPIOrigin) ?? ""
        appleTTMLCard = AppleTTMLCardStore.load()
        mergeAppleTTMLTranslation =
            defaults.object(forKey: Keys.mergeAppleTTMLTranslation) as? Bool ?? true
        autoHideImmersiveControls =
            defaults.object(forKey: Keys.autoHideImmersiveControls) as? Bool ?? true
        showsChromeWakeHint =
            defaults.object(forKey: Keys.showsChromeWakeHint) as? Bool ?? true
        lyricsFocusPosition = defaults.object(forKey: Keys.lyricsFocusPosition) as? Double ?? 0.27
        animatedArtwork =
            defaults.object(forKey: Keys.animatedArtwork) as? Bool ?? false
        autoCheckLxUpdates =
            defaults.object(forKey: Keys.autoCheckLxUpdates) as? Bool ?? false
        preferVerbatimLyrics = defaults.object(forKey: Keys.preferVerbatimLyrics) as? Bool ?? true
        showsLyricSource = defaults.object(forKey: Keys.showsLyricSource) as? Bool ?? true
        // 默认顺序把 QQ、酷狗排在网易云前面：这两家的词基本都带逐字时间，
        // 网易云大量老歌只有整行 LRC。旧版本存下来的默认顺序等于老默认值
        // （网易云打头），一并迁到新默认，否则老用户永远轮不到逐字词。
        let legacyDefaultOrder = [LyricPlatform.netease, .qqmusic, .kugou].map(\.rawValue)
        let newDefaultOrder = LyricPlatform.defaultOrder.map(\.rawValue)
        let savedOrder = defaults.stringArray(forKey: Keys.lyricSourceOrder)
        let usesLegacyOrder = savedOrder == legacyDefaultOrder
        lyricSourceOrder = usesLegacyOrder ? newDefaultOrder : (savedOrder ?? newDefaultOrder)
        lyricsFontSize = defaults.object(forKey: Keys.lyricsFontSize) as? Double ?? 32
        lyricsFontWeight = defaults.object(forKey: Keys.lyricsFontWeight) as? Double ?? 0.8
        duetLeftInset = defaults.object(forKey: Keys.duetLeftInset) as? Double ?? 5
        lyricsEngine = defaults.string(forKey: Keys.lyricsEngine).flatMap(LyricsEngine.init) ?? .modern
        let savedOffset = defaults.object(forKey: Keys.immersiveControlsOffset) as? Double
        // 旧版默认 0（贴底、按钮悬空）。没有存过、或仍是旧默认值的，
        // 一律挪到新的默认位置；手动调过的保持不动。
        let controlsOffset = (savedOffset == nil || savedOffset == 0)
            ? Self.immersiveControlsDefaultOffset
            : (savedOffset ?? Self.immersiveControlsDefaultOffset)
        immersiveControlsOffset = min(
            max(controlsOffset, Self.immersiveControlsOffsetRange.lowerBound),
            Self.immersiveControlsOffsetRange.upperBound)
        // 大封面默认位置改为 16（原来 -16）；没存过、或仍是旧默认值的，
        // 一律迁到新默认，手动调过的保持不动。
        let savedArtworkOffset = defaults.object(forKey: Keys.immersiveArtworkOffset) as? Double
        let artworkOffset = (savedArtworkOffset == nil || savedArtworkOffset == -16)
            ? Self.immersiveArtworkDefaultOffset
            : (savedArtworkOffset ?? Self.immersiveArtworkDefaultOffset)
        immersiveArtworkOffset = min(
            max(artworkOffset, Self.immersiveArtworkOffsetRange.lowerBound),
            Self.immersiveArtworkOffsetRange.upperBound)
        let savedLyricsOffset = defaults.object(forKey: Keys.portraitLyricsOffset) as? Double ?? 0
        portraitLyricsOffset = min(
            max(savedLyricsOffset, Self.portraitLyricsOffsetRange.lowerBound),
            Self.portraitLyricsOffsetRange.upperBound)
        autoPlayOnLaunch = defaults.object(forKey: Keys.autoPlayOnLaunch) as? Bool ?? false
        // 旧的「高度倍率」已废除，清掉遗留值，免得下次误读。
        defaults.removeObject(forKey: "settings.immersiveControlsHeight")
        showsVipBadge = defaults.object(forKey: Keys.showsVipBadge) as? Bool ?? false
        autoCheckUpdates = defaults.object(forKey: Keys.autoCheckUpdates) as? Bool ?? true
        showDesktopLyrics = defaults.object(forKey: Keys.desktopLyrics) as? Bool ?? false
        automixEnabled = defaults.object(forKey: Keys.automix) as? Bool ?? false
        automixTransitionsEnabled =
            defaults.object(forKey: Keys.automixTransitions) as? Bool ?? true
        automixOrderEnabled = defaults.object(forKey: Keys.automixOrder) as? Bool ?? false
        automixStemsEnabled = defaults.object(forKey: Keys.automixStems) as? Bool ?? false
        loudnessCompensationEnabled =
            defaults.object(forKey: Keys.loudnessCompensation) as? Bool ?? true
        autoMixLeadSeconds =
            defaults.object(forKey: Keys.autoMixLead) as? Double ?? 0
        autoMixAlways = defaults.object(forKey: Keys.autoMixAlways) as? Bool ?? false
        audioCacheLimit = (defaults.object(forKey: Keys.audioCacheLimit) as? Int64)
            ?? Self.defaultAudioCacheLimit
        #if os(macOS)
        outputDeviceUID = defaults.string(forKey: Keys.outputDevice) ?? ""
        #endif
        desktopLyricsCentered = defaults.object(forKey: Keys.desktopLyricsCentered) as? Bool ?? false
        showMainWindowAmbientBackground = defaults.object(
            forKey: Keys.mainWindowAmbientBackground
        ) as? Bool ?? true
        let storedAmbientBackgroundIntensity = defaults.object(
            forKey: Keys.mainWindowAmbientBackgroundIntensity
        ) as? Double ?? 1
        mainWindowAmbientBackgroundIntensity = min(
            max(storedAmbientBackgroundIntensity, Self.mainWindowAmbientBackgroundIntensityRange.lowerBound),
            Self.mainWindowAmbientBackgroundIntensityRange.upperBound
        )
        #if os(iOS)
        soundEffectPreset = SoundEffectPreferences.preset(
            from: defaults, key: Keys.soundEffectPreset)
        customEqualizerGains = SoundEffectPreferences.customConfiguration(
            from: defaults, key: Keys.customEqualizerGains).gains
        publishSoundEffectParameters()
        #endif
    }
}

/// 聆澜卡密只留在本机钥匙串：不进 UserDefaults，也不跟随设置同步。
enum AppleTTMLCardStore {
    private static let service = "sb.moe.kumone.apple-ttml"
    private static let account = "card"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func load() -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    static func save(_ card: String) {
        SecItemDelete(baseQuery as CFDictionary)
        guard !card.isEmpty, let data = card.data(using: .utf8) else { return }
        var item = baseQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
