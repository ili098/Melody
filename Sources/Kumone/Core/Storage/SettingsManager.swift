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
        static let animatedArtwork = "settings.animatedArtwork"
        static let autoCheckLxUpdates = "settings.autoCheckLxUpdates"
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

    ///
    @Published var downloadQuality: AudioQuality? {
        didSet {
            UserDefaults.standard.set(downloadQuality?.rawValue, forKey: Keys.downloadQuality)
        }
    }

    var effectiveDownloadQuality: AudioQuality { downloadQuality ?? audioQuality }

    static let audioCacheSizeRangeMB = 100...10_000
    static let audioCacheSizeStepMB = 100

    /// Use locally stored audio files before resolving a remote source and
    /// retain completed remote playback for future requests.
    @Published var enableAudioCache: Bool {
        didSet { UserDefaults.standard.set(enableAudioCache, forKey: Keys.enableAudioCache) }
    }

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

    @Published var showBeatVignette: Bool {
        didSet { UserDefaults.standard.set(showBeatVignette, forKey: Keys.showBeatVignette) }
    }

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
            guard !verbatimLyrics else {
                UserDefaults.standard.set(true, forKey: Keys.verbatimLyrics)
                return
            }
            verbatimLyrics = true
        }
    }


    @Published var smartLyricMatching: Bool {
        didSet { UserDefaults.standard.set(smartLyricMatching, forKey: Keys.smartLyricMatching) }
    }

    @Published var autoHideImmersiveControls: Bool {
        didSet {
            UserDefaults.standard.set(
                autoHideImmersiveControls, forKey: Keys.autoHideImmersiveControls)
        }
    }

    @Published var showsChromeWakeHint: Bool {
        didSet {
            UserDefaults.standard.set(
                showsChromeWakeHint, forKey: Keys.showsChromeWakeHint)
        }
    }

    @Published var onlineTTMLLyrics: Bool {
        didSet { UserDefaults.standard.set(onlineTTMLLyrics, forKey: Keys.onlineTTMLLyrics) }
    }

    @Published var appleTTMLLyrics: Bool {
        didSet { UserDefaults.standard.set(appleTTMLLyrics, forKey: Keys.appleTTMLLyrics) }
    }

    @Published var appleTTMLSourceName: String {
        didSet { UserDefaults.standard.set(appleTTMLSourceName, forKey: Keys.appleTTMLSourceName) }
    }

    @Published var appleTTMLAPIOrigin: String {
        didSet { UserDefaults.standard.set(appleTTMLAPIOrigin, forKey: Keys.appleTTMLAPIOrigin) }
    }

    @Published var appleTTMLCard: String {
        didSet { AppleTTMLCardStore.save(appleTTMLCard) }
    }

    @Published var mergeAppleTTMLTranslation: Bool {
        didSet {
            UserDefaults.standard.set(
                mergeAppleTTMLTranslation, forKey: Keys.mergeAppleTTMLTranslation)
        }
    }

    @Published var preferVerbatimLyrics: Bool {
        didSet { UserDefaults.standard.set(preferVerbatimLyrics, forKey: Keys.preferVerbatimLyrics) }
    }

    @Published var lyricSourceOrder: [String] {
        didSet { UserDefaults.standard.set(lyricSourceOrder, forKey: Keys.lyricSourceOrder) }
    }

    @Published var showsLyricSource: Bool {
        didSet { UserDefaults.standard.set(showsLyricSource, forKey: Keys.showsLyricSource) }
    }

    var lyricMatchOptions: LyricMatchOptions {
        var order = lyricSourceOrder.compactMap(LyricPlatform.init(rawValue:))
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
            appleAPIOrigin: appleTTMLAPIOrigin)
    }


    static let lyricsFontSizeRange: ClosedRange<Double> = 16...44
    static let lyricsFontWeightRange: ClosedRange<Double> = 0...1
    static let lyricsFocusPosition: Double = 0.27
    static let lyricsHorizontalInset: Double = 5
    static let immersiveControlsOffsetRange: ClosedRange<Double> = -90...56
    static let immersiveArtworkOffsetRange: ClosedRange<Double> = -120...120
    static let portraitLyricsOffsetRange: ClosedRange<Double> = -36...36
    static let immersiveControlsDefaultOffset: Double = 12
    static let immersiveArtworkDefaultOffset: Double = 16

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

    @Published var animatedArtwork: Bool {
        didSet {
            UserDefaults.standard.set(animatedArtwork, forKey: Keys.animatedArtwork)
        }
    }

    @Published var autoCheckLxUpdates: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckLxUpdates, forKey: Keys.autoCheckLxUpdates)
        }
    }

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

    @Published var autoPlayOnLaunch: Bool {
        didSet { UserDefaults.standard.set(autoPlayOnLaunch, forKey: Keys.autoPlayOnLaunch) }
    }

    @Published var showsVipBadge: Bool {
        didSet { UserDefaults.standard.set(showsVipBadge, forKey: Keys.showsVipBadge) }
    }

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

    @Published var autoMixAlways: Bool {
        didSet {
            UserDefaults.standard.set(autoMixAlways, forKey: Keys.autoMixAlways)
        }
    }

    @Published var autoMixLeadSeconds: Double {
        didSet {
            UserDefaults.standard.set(autoMixLeadSeconds, forKey: Keys.autoMixLead)
        }
    }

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
        downloadQuality = defaults.string(forKey: Keys.downloadQuality).flatMap(AudioQuality.init)
        //
        #if os(iOS)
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
        let storedPlayerBackgroundStyle = defaults.string(forKey: Keys.playerBackgroundStyle)
            .flatMap(PlayerBackgroundStyle.init) ?? .artworkGradient
        playerBackgroundStyle = storedPlayerBackgroundStyle == .fluidArtwork
            ? .artworkGradient
            : storedPlayerBackgroundStyle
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
        animatedArtwork =
            defaults.object(forKey: Keys.animatedArtwork) as? Bool ?? false
        autoCheckLxUpdates =
            defaults.object(forKey: Keys.autoCheckLxUpdates) as? Bool ?? false
        preferVerbatimLyrics = defaults.object(forKey: Keys.preferVerbatimLyrics) as? Bool ?? true
        showsLyricSource = defaults.object(forKey: Keys.showsLyricSource) as? Bool ?? true
        let legacyDefaultOrder = [LyricPlatform.netease, .qqmusic, .kugou].map(\.rawValue)
        let newDefaultOrder = LyricPlatform.defaultOrder.map(\.rawValue)
        let savedOrder = defaults.stringArray(forKey: Keys.lyricSourceOrder)
        let usesLegacyOrder = savedOrder == legacyDefaultOrder
        lyricSourceOrder = usesLegacyOrder ? newDefaultOrder : (savedOrder ?? newDefaultOrder)
        lyricsFontSize = defaults.object(forKey: Keys.lyricsFontSize) as? Double ?? 32
        lyricsFontWeight = defaults.object(forKey: Keys.lyricsFontWeight) as? Double ?? 0.8
        defaults.removeObject(forKey: "settings.lyricsEngine")
        defaults.removeObject(forKey: "settings.lyricsFocusPosition")
        defaults.removeObject(forKey: "settings.lyricsDuetLeftInset")
        let savedOffset = defaults.object(forKey: Keys.immersiveControlsOffset) as? Double
        let controlsOffset = (savedOffset == nil || savedOffset == 0)
            ? Self.immersiveControlsDefaultOffset
            : (savedOffset ?? Self.immersiveControlsDefaultOffset)
        immersiveControlsOffset = min(
            max(controlsOffset, Self.immersiveControlsOffsetRange.lowerBound),
            Self.immersiveControlsOffsetRange.upperBound)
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
        ) as? Bool ?? false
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
