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

///
struct TTMLPresentation: Equatable {
    let document: LyricsDocument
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
    @Published private(set) var lyricsTrackID: Int?
    @Published private(set) var lyricsPhase: LyricsLoadPhase = .idle
    @Published private(set) var lyricOrigin: LyricOrigin?
    @Published private(set) var lyricTTML: TTMLPresentation?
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

    private var autoMixBackend: AutoMixPlaybackBackend?
    private var autoMixObservations: Set<AnyCancellable> = []
    private var autoMixRemoteURL: URL?
    private var autoMixDurationMS: Int?
    private var retiringCacheLease: UUID?
    private var retiringOfflineLease: OfflinePlaybackLease?
    private var usesAutoMixEngine = false
    private var stallWatchdog: Task<Void, Never>?

    /// Live playback position straight from the player, for smooth per-frame
    /// karaoke highlighting (the published `progress` is intentionally coarse).
    var livePlaybackTime: TimeInterval {
        if usesAutoMixEngine {
            if let t = autoMixBackend?.position {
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

    private static var audioOutputLatency: TimeInterval {
        let session = AVAudioSession.sharedInstance()
        let output = session.outputLatency.isFinite ? session.outputLatency : 0
        let io = session.ioBufferDuration.isFinite ? session.ioBufferDuration : 0
        return max(0, output + io)
    }

    var isAutoMixEngaged: Bool { usesAutoMixEngine }

    var autoMixDebugSnapshot: (raw: TimeInterval, lead: TimeInterval, isFile: Bool, deck: String)? {
        guard usesAutoMixEngine, let backend = autoMixBackend, let raw = backend.position else {
            return nil
        }
        return (raw, backend.audibleLead, backend.hasLocalFile, String(describing: backend.activeDeck))
    }

    ///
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
    private var lowerQualityAttempts = 0
    private var didAutoAdvanceOnFailure = false
    private var didDelayRetry = false
    private var resolveTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var preloadedLyrics: [Int: ResolvedLyric] = [:]
    private var lyricPreloadTask: Task<Void, Never>?
    @Published private(set) var beatGrid: [TimeInterval] = []
    private var consecutiveFailures = 0
    /// Why the last playback URL request failed, when it failed in transit
    /// or the service refused it, rather than answering with no URL. Named
    /// in the 无法播放 toast, as on macOS (#209).
    private(set) var lastResolveFailure: String?
    /// The code the service answered with when it gave no URL, named only
    /// when the song itself shows no reason it can't be played.
    private var lastRefusalCode: Int?
    private static let resolveLog = Logger(subsystem: "sb.moe.kumone", category: "playback")
    private var attemptedUnblockSources: Set<AudioSourceID> = []
    private var currentUnblockSourceID: AudioSourceID?
    private var lxScriptForCurrentItem: String?
    private var lxFailedScriptIDs: Set<String> = []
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
    private var preloadArmTrackID: Int?
    private var preloadTask: Task<Void, Never>?
    private var preloadedLyricTrackID: Int?

    private var preloadedURLs: [Int: PreloadedURL] = [:]
    private var preloadURLTask: Task<Void, Never>?
    private var activeResolveCount = 0
    private let preloadURLTTL: TimeInterval = 300

    private struct PreloadedURL {
        let url: URL
        let timestamp: Date
        let scriptID: String
        let scriptName: String
        let quality: String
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
    ///
    private var lastSeekTarget: TimeInterval = 0
    private var lastSeekAt = ContinuousClock.now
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

    func moveUpcomingTracks(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !isFMMode else { return }
        let pinned = playNextList.count
        let moved = source.filter { $0 >= pinned }.map { $0 - pinned }.sorted()
        guard !moved.isEmpty else { return }
        let visible = Array(upcomingTracks.dropFirst(pinned))
        guard moved.allSatisfy({ $0 < visible.count }) else { return }
        let dropIndex = min(max(0, destination - pinned), visible.count)
        var anchorID: Int?
        if dropIndex < visible.count {
            anchorID = visible.enumerated()
                .first(where: { $0.offset >= dropIndex && !moved.contains($0.offset) })?
                .element.id
        }
        let moving = moved.map { visible[$0] }
        let floor = currentIndex + 1
        if shuffleEnabled {
            Self.reorder(&shuffledQueue, moving: moving, before: anchorID, notBefore: floor)
            Self.reorder(&queue, moving: moving, before: anchorID, notBefore: 0)
        } else {
            Self.reorder(&queue, moving: moving, before: anchorID, notBefore: floor)
            Self.reorder(&shuffledQueue, moving: moving, before: anchorID, notBefore: 0)
        }
    }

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
        currentTrack = track
        PlaybackCacheCatalog.shared.note(track)
        isPlaying = true
        scheduleLyricPreload()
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
        guard !Task.isCancelled, generation == resolveGeneration else { return }
        activeResolveCount += 1
        defer { activeResolveCount -= 1 }
        let quality = qualityOverride ?? SettingsManager.shared.audioQuality.rawValue
        let lxQualityOverride = qualityOverride.map { LxPlaybackService.lxQuality(from: $0) }
        let allowsUnblock = SettingsManager.shared.canResolveUnblockedTracks
            && !track.isCloud && track.programID == nil
        //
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

        if !track.isCloud, track.programID == nil {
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

            if let cached = preloadedURLs[track.id],
               Date().timeIntervalSince(cached.timestamp) < preloadURLTTL {
                preloadedURLs[track.id] = nil
                servedQuality = cached.quality
                isTrial = false
                lxScriptForCurrentItem = cached.scriptID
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
                MusicURLCache.removeAll(forTrackID: track.id)
                lxFailedScriptIDs.insert(cached.scriptID)
            }

            var triedScripts = lxFailedScriptIDs
            for _ in 0..<5 {
                guard let lx = await LxPlaybackService.shared.resolveURL(
                    for: track, excluding: triedScripts, quality: lxQualityOverride,
                    validates: qualityOverride != nil || lowerQualityAttempts > 0 || didDelayRetry
                ) else { break }
                guard generation == resolveGeneration else { return }

                servedQuality = lx.quality
                isTrial = false
                lxScriptForCurrentItem = lx.scriptID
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

                triedScripts.insert(lx.scriptID)
                lxFailedScriptIDs.insert(lx.scriptID)
                lastResolveFailure = String(
                    localized: "\(lx.scriptName) 给出的地址无法播放")
            }

            guard generation == resolveGeneration else { return }
            lastResolveFailure = LxPlaybackService.shared.lastError ?? lastResolveFailure
                ?? String(localized: "所有音源均不可用")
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
        var fellBackToStandard = false
        do {
            data = try await MusicAPI.songURLRetrying(ids: [track.id], level: quality).first
            if data?.url == nil, quality != AudioQuality.standard.rawValue {
                data = try await MusicAPI.songURLRetrying(ids: [track.id], level: AudioQuality.standard.rawValue).first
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
            //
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

    ///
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

    ///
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

    private func announceLxSwitch(_ lx: LxResolvedURL) {
        let label = Self.qualityText(lx.quality)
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
        isPlaying = false
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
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

    ///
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

        if let lxID = lxScriptForCurrentItem {
            MusicURLCache.removeAll(forTrackID: track.id)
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
            if !didAutoAdvanceOnFailure {
                didAutoAdvanceOnFailure = true
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: "LX", quality: "-",
                    error: String(localized: "地址无法播放，按失败策略播下一首"))
                Task { @MainActor [weak self] in
                    guard let self, generation == self.resolveGeneration else { return }
                    guard self.nextCandidates().first?.track.id != track.id else { return }
                    self.next()
                }
                return
            }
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

    private func scheduleLyricPreload() {
        lyricPreloadTask?.cancel()
        guard !usesOfflineQueue else { return }
        lyricPreloadTask = Task { [weak self] in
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
            if self.preloadedLyrics.count > 2 {
                self.preloadedLyrics.removeValue(forKey: current.id)
            }
        }
    }

    private func loadLyrics(for track: Track, generation: Int) async {
        lyricsPhase = .loading
        let scope = offlineAccountScope
        if let preloaded = preloadedLyrics.removeValue(forKey: track.id) {
            publishLyrics(preloaded, track: track, scope: scope)
            return
        }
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
        //
        var resolved = await Self.waitForLyrics(resolverTask, seconds: 20)
        guard !Task.isCancelled, generation == resolveGeneration else { return }
        if let resolved {
            publishLyrics(resolved, track: track, scope: scope)
            return
        }
        if lyrics?.isEmpty != false { lyricsPhase = .empty }
        resolved = await Self.waitForLyrics(resolverTask, seconds: 6)
        guard !Task.isCancelled, generation == resolveGeneration,
              currentTrack?.id == track.id else { return }
        if let resolved {
            publishLyrics(resolved, track: track, scope: scope)
            return
        }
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

    private func publishLyrics(_ resolved: ResolvedLyric, track: Track, scope: String?) {
        lyricsTrackID = track.id
        lyrics = resolved.lyrics
        lyricOrigin = resolved.origin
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

    private func installTTML(_ raw: String, track: Track, baseline: ParsedLyrics) {
        ttmlTask?.cancel()
        let generation = resolveGeneration
        ttmlTask = Task { [weak self] in
            guard let document = try? await TTMLDecoder().decodeAsync(Data(raw.utf8)),
                  !document.groups.isEmpty else { return }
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
            var merged = document
            Self.mergeTranslations(from: baseline, into: &merged)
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

    ///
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
            guard generation == self.resolveGeneration,
                  self.currentTrack?.id == track.id,
                  self.lyricsTrackID == track.id else { return }
            self.lyricTTML = TTMLPresentation(
                document: upgrade.document, shift: upgrade.shift)
            self.lyricOrigin = upgrade.origin
        }
    }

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

    ///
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
        autoMixBackend?.schedulePrefetch()
        queuePrefetcher.update(nil)
        guard isPlaying, !isBuffering,
              SettingsManager.shared.preloadsNextTrack,
              let current = currentTrack else { return }
        armNextTrackPreload(for: current.id)
    }

    ///
    private func armNextTrackPreload(for trackID: Int) {
        guard preloadArmTrackID != trackID else { return }
        preloadArmTrackID = trackID
        preloadTask?.cancel()
        preloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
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

            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self.currentTrack?.id == trackID else { return }
            await self.preloadNextLyrics()
        }
    }

    ///
    @discardableResult
    private func preloadNextTrackURL() async -> Bool {
        guard SettingsManager.shared.preloadsNextTrack else { return false }
        guard let next = nextCandidates().first?.track else { return false }
        guard next.id != currentTrack?.id, !next.isCloud, next.programID == nil else { return false }
        if let cached = preloadedURLs[next.id],
           Date().timeIntervalSince(cached.timestamp) < preloadURLTTL { return true }
        guard LxPlaybackService.shared.hasEnabledScript else { return false }
        guard activeResolveCount == 0 else { return false }

        preloadURLTask?.cancel()
        let task = Task { [weak self] in
            guard let lx = await LxPlaybackService.shared.resolveURL(
                for: next, silent: true) else { return }
            guard let self, !Task.isCancelled else { return }
            guard self.currentTrack?.id != next.id else { return }
            self.preloadedURLs[next.id] = PreloadedURL(
                url: lx.url, timestamp: Date(),
                scriptID: lx.scriptID, scriptName: lx.scriptName,
                quality: lx.quality, platform: lx.platform)
            if self.preloadedURLs.count > 3,
               let oldest = self.preloadedURLs.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                self.preloadedURLs[oldest] = nil
            }
            Task { @MainActor [weak self] in
                let alive = await Self.probePreloadedURL(lx.url)
                guard !alive, let self else { return }
                if self.preloadedURLs[next.id]?.url == lx.url {
                    self.preloadedURLs[next.id] = nil
                }
            }
        }
        preloadURLTask = task
        await task.value
        return preloadedURLs[next.id] != nil
    }

    ///
    private nonisolated static func probePreloadedURL(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            if http.statusCode == 405 { return true }
            return (200..<400).contains(http.statusCode)
        } catch {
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
///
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
        if let handoverAt = lastAutoMixHandoverAt,
           handoverAt.duration(to: .now) < .seconds(2),
           duration > 1, position > duration + 1 {
            return
        }
        if lastSeekAt.duration(to: .now) < .seconds(3) {
            if position < lastSeekTarget - 0.35 { return }
            if abs(position - lastSeekTarget) > 1.5 { return }
        }
        let lead = autoMixBackend?.audibleLead ?? 0
        let audible = max(0, position - lead)
        updateLyricsCursor(at: audible)
        if abs(audible - progress) > 0.45 {
            progress = audible
            NowPlayingManager.shared.updateElapsed(audible, rate: isPlaying ? 1 : 0)
        }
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
