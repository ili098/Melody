#if os(iOS)
import SwiftUI
import UIKit
import Combine
import CoreGraphics
import MelismaBackground
import MelismaKit
import MelismaStage

///
///
@MainActor
final class MelismaLyricsModel: ObservableObject {
    let lyricsView: LyricsView
    let stageView: MelismaStageView?

    private var cancellables = Set<AnyCancellable>()
    private var appearanceCancellables = Set<AnyCancellable>()
    private let compact: Bool
    private let horizontal: Bool
    private var baseConfiguration = LyricsConfiguration()
    private var installedLyrics: ParsedLyrics?
    private var installedTTML: TTMLPresentation?
    private var installedTTMLShift: TimeInterval = 0
    private var lastReloadInputs: (lyrics: ParsedLyrics?, ttml: TTMLPresentation?, duration: TimeInterval)?
    private var installedDuration: TimeInterval = -1
    private var installedVerbatim = true
    private var installedTranslation = true
    private var lineTimingOnly = false
    private var installedTrackKey: String?
    private var cascadeSeekPending = false
    private var cascadeSeekDeadline = ContinuousClock.now

    private var heartbeat: Timer?
    private var lastPushedTime: TimeInterval = -1
    private var lastAdvanceAt = ContinuousClock.now

    var onUserScroll: ((CGFloat) -> Void)?
    var onUserScrollEnded: (() -> Void)?
    private var stageBottomInset: CGFloat = 0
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
        config.typography.fontSize = compact ? 17 : (horizontal ? 22 : 27)
        config.typography.fontWeight = Self.legacyFontWeight(compact ? 0.72 : 0.6)
        config.typography.cjkFontFamily = nil
        config.typography.secondaryFontWeight = Self.legacyFontWeight(0.2)
        config.layout.focusPosition = compact ? 0.5 : (horizontal ? 0.44 : 0.40)
        config.layout.focusAnchor = .center
        config.layout.focusOffset = 0
        config.appearance.palette = .dark
        if usesStage {
            config.appearance.contentOpacity = 1.0
        }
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
        config.layout.interludeDotScale = 1.9
        config.motion.focusesInterludeSlot = false
        config.motion.compactsInterludeSlot = false
        baseConfiguration = config
        lyricsView.configuration = config
        lyricsView.defersSurfaceBlendToHost = !usesStage
        lyricsView.automaticDisplayUpdates = true
        lyricsView.onLineTap = { [weak self] event in
            guard let self, event.seekTime.isFinite else { return }
            self.onLyricTap?()
            self.cascadeSeekPending = true
            self.cascadeSeekDeadline = ContinuousClock.now + .seconds(2)
            self.onSeek?(event.seekTime - self.installedTTMLShift)
        }
        lyricsView.onUserScroll = { [weak self] event in
            guard let self else { return }
            if event.phase == .ended {
                self.onUserScrollEnded?()
                return
            }
            guard event.phase == .changed else { return }
            self.onUserScroll?(-CGFloat(event.delta))
        }
        lyricsView.onLongPress = { _ in }
        lyricsView.showsRowVisibilityMenuItems = false
        observeAppearance()
    }

    private func observeAppearance() {
        guard !compact else { return }
        applyAppearance()
        SettingsManager.shared.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.applyAppearance() }
            }
            .store(in: &appearanceCancellables)
    }

    private func applyAppearance() {
        guard !compact else { return }
        lyricsView.configuration = configuration(lineTimingOnly: lineTimingOnly)
        lyricsView.setNeedsLayout()
        lyricsView.layoutIfNeeded()
    }

    ///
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

    private func configuration(lineTimingOnly: Bool) -> LyricsConfiguration {
        var config = baseConfiguration
        if !compact {
            let settings = SettingsManager.shared
            config.typography.fontSize = settings.lyricsFontSize
            config.typography.fontWeight = Self.legacyFontWeight(settings.lyricsFontWeight)
            config.layout.horizontalPadding = SettingsManager.lyricsHorizontalInset + (stageView != nil ? 32 : 0)
            let focus = horizontal ? 0.44 : SettingsManager.lyricsFocusPosition
            config.layout.focusPosition = focus
            if stageView != nil {
                config.layout.focusOffset = -Double(stageBottomInset) * focus
                config.effects.bottomEdgeFadeFraction = stageBottomInset > 0.5 ? 0.16 : 0.03
            }
            config.content.showsTranslation = settings.showLyricsTranslation
            config.content.showsRomanization = settings.lyricsAnnotation == .romaji
            config.content.showsRuby = settings.lyricsAnnotation == .furigana
        }
        config.effects.forcesLineTiming = lineTimingOnly
        return config
    }

    ///
    func bind(player: PlayerService) {
        unbind()
        player.clock.$progress
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        player.$isBuffering
            .removeDuplicates()
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                self.push(player)
            }
            .store(in: &cancellables)

        heartbeat?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self, weak player] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                guard let player else { return }
                self.push(player)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
    }

    private func push(_ player: PlayerService) {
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
        let time = player.livePlaybackTime + installedTTMLShift
        let timeJump = abs(time - lastPushedTime)
        if timeJump > 0.01 {
            lastPushedTime = time
            lastAdvanceAt = now
        }
        let stalled = player.isPlaying && (now - lastAdvanceAt) > .milliseconds(500)
        let playing = player.isPlaying && !stalled
        if cascadeSeekPending, now > cascadeSeekDeadline {
            cascadeSeekPending = false
        }
        let rendered = lyricsView.lastFrame?.timeline.time ?? lastPushedTime
        if lyricsView.isFollowing, cascadeSeekPending,
           abs(time - rendered) > 0.2 {
            cascadeSeekPending = false
            _ = lyricsView.synchronize(
                time: time, playing: playing, seek: true, motion: .cascade)
        } else if timeJump > 0.5 {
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

    func forceRedraw() {
        guard lyricsView.document?.groups.isEmpty == false else { return }
        lyricsView.setNeedsLayout()
        lyricsView.layoutIfNeeded()
        _ = lyricsView.render(at: CACurrentMediaTime())
    }

    func setChromeHidden(_ hidden: Bool) {
        _ = hidden
    }

    ///
    func setStageBottomInset(_ inset: CGFloat) {
        guard stageView != nil else { return }
        let clamped = max(0, inset)
        guard abs(clamped - stageBottomInset) > 0.5 else { return }
        stageBottomInset = clamped
        lyricsView.configuration = configuration(lineTimingOnly: lineTimingOnly)
        lyricsView.setNeedsLayout()
    }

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

    func reload(
        _ lyrics: ParsedLyrics?,
        ttml: TTMLPresentation? = nil,
        duration: TimeInterval,
        force: Bool = false
    ) {
        lastReloadInputs = (lyrics, ttml, duration)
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
        let hasAnyWordTiming = parsed.lines.contains { ($0.words?.count ?? 0) > 1 }

        for (index, line) in parsed.lines.enumerated() {
            let start = line.time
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

        return MelismaKit.LyricsDocument(
            groups: groups,
            title: "",
            mediaDuration: duration,
            declaredTimingMode: .word,
            diagnostics: []
        )
    }
}

///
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
    var edgeFade: Bool = true
    var chromeHidden: Bool = false
    var bottomOpaque: CGFloat = 0.86
    var bottomFadeEnd: CGFloat = 0.97
    var onUserScroll: ((CGFloat) -> Void)? = nil
    var onLyricTap: (() -> Void)? = nil
    var active: Bool = true

    var body: some View {
        MelismaLyricsViewRepresentable(view: model.lyricsView) { [model] _ in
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

    private var hasLyrics: Bool {
        player.lyrics?.isEmpty == false || player.lyricTTML != nil
    }

}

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
            MelismaLyricsSurface(model: model, edgeFade: true)
                .allowsHitTesting(false)

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
        }
        .frame(height: 160)
    }
}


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

struct MelismaLyricsStageSurface: View {
    @ObservedObject var model: MelismaLyricsModel
    @EnvironmentObject private var player: PlayerService
    let artwork: CGImage?
    let lyricsFrame: CGRect?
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
