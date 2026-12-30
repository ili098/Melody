#if os(iOS)
import SwiftUI
import UIKit
import Combine
import MelismaLegacyKit
import MelismaKit

/// 旧版歌词组件（MelismaKit 0.4.0，CoreAnimation 图层渲染）。
///
/// 与 `MelismaLyricsModel`（新版 Metal）并存，由设置里的「歌词组件」开关
/// 决定用哪一个。这里沿用旧版 Kumone 的配置：字号 27/22/17、焦点 0.40、
/// 左右各 20pt、模糊 1.0、补扫窗口 0.02–0.06 等，保证观感就是用户熟悉的那版。
@MainActor
final class MelismaLegacyModel: ObservableObject {
    let lyricsView = LegacyLyricsView(frame: .zero)

    private var cancellables = Set<AnyCancellable>()
    private var appearanceCancellables = Set<AnyCancellable>()
    private let compact: Bool
    private let horizontal: Bool
    private var baseConfiguration = LegacyLyricsConfiguration()
    private var installedLyrics: ParsedLyrics?
    private var installedTTML: LegacyTTMLPresentation?
    private var installedTTMLSource: TTMLPresentation?
    private var installedTTMLShift: TimeInterval = 0
    private var cascadeSeekPending = false
    private var cascadeSeekDeadline = ContinuousClock.now
    private var visibleAlignHeight: CGFloat = 0
    private var chromeIsHidden = false
    private var lastReloadInputs: (lyrics: ParsedLyrics?, ttml: TTMLPresentation?, duration: TimeInterval)?
    private var installedDuration: TimeInterval = -1
    private var installedVerbatim = true
    private var installedTranslation = true
    private var lineTimingOnly = false
    private var installedTrackKey: String?
    private var heartbeat: Timer?
    private var lastPushedTime: TimeInterval = -1
    private var lastAdvanceAt = ContinuousClock.now
    private let panGate = LegacyVerticalPanGate()

    var onUserScroll: ((CGFloat) -> Void)?
    var onLyricTap: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)? {
        didSet {
            lyricsView.onSeek = { [weak self] time in
                guard let self, time.isFinite else { return }
                self.onLyricTap?()
                self.cascadeSeekPending = true
                self.cascadeSeekDeadline = ContinuousClock.now + .seconds(2)
                // 渲染器给的是文档时间；TTML 平移过时，播放器要的是真实媒体时间。
                self.onSeek?(time - self.installedTTMLShift)
            }
        }
    }

    init(compact: Bool = false, horizontal: Bool = false) {
        self.compact = compact
        self.horizontal = horizontal
        var config = LegacyLyricsConfiguration()
        config.fontSize = compact ? 17 : (horizontal ? 22 : 27)
        config.fontWeight = compact ? 0.72 : 0.6
        // 与新版的字体路径对齐：都交给系统字体（SF Pro + 系统 CJK fallback）
        // 的九档字重，不再让 CJK 单独走 "PingFang SC" 家族名。
        config.fontNameCJK = nil
        config.alignPosition = compact ? 0.5 : (horizontal ? 0.44 : 0.40)
        config.springDuration = 0.5
        config.springBounce = 0.6
        config.showTranslation = true
        config.showRomanization = true
        config.showRuby = true
        config.interludeDotScale = 1.9
        config.interludeTakesFocus = false
        config.palette.mainActive = .white
        config.palette.mainInactive = LegacyLyricsColor(1, 1, 1, alpha: 0.45)
        config.palette.lineTimingInactive = LegacyLyricsColor(1, 1, 1, alpha: 0.45)
        config.preserveCompletedHighlight = false
        config.palette.translation = LegacyLyricsColor(1, 1, 1, alpha: 0.3)
        config.palette.lineTimingSubInactive = LegacyLyricsColor(1, 1, 1, alpha: 0.3)
        config.motion.blurRadius = 1.0
        config.motion.maximumBlurRadius = 2.0
        config.motion.catchUpMinimum = 0.02
        config.motion.catchUpMaximum = 0.06
        config.motion.blurTransition = 0
        config.fpsCap = 0
        config.cacheBudgetBytes = 16 * 1024 * 1024
        baseConfiguration = config
        lyricsView.configuration = config
        lyricsView.automaticDisplayUpdates = true
        // 长按不弹「复制歌词」菜单（Kumone 只要跳句/滚动，不要菜单）。
        lyricsView.showsCopyMenu = false
        // onSeek 的接线放在属性的 didSet 里（宿主在 onAppear 赋值时接上）。
        lyricsView.onUserScrollDelta = { [weak self] delta in
            self?.onUserScroll?(delta)
        }
        relaxHorizontalDrag()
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
        lyricsView.refreshLayout()
    }

    private func configuration(lineTimingOnly: Bool) -> LegacyLyricsConfiguration {
        var config = baseConfiguration
        if !compact {
            let settings = SettingsManager.shared
            config.fontSize = settings.lyricsFontSize
            config.fontWeight = settings.lyricsFontWeight
            // 沉浸页旧版歌词列会把视图横向放大到全屏（见 NowPlayingView），
            // 原来内容区左右各 32pt 的边距折算进歌词内边距，避免行首字形
            // 被内容区边界裁掉，同时保持和以前一致的视觉边距。
            config.duetLeftInset = settings.duetLeftInset + 32
            config.duetRightInset = settings.duetLeftInset + 32
            config.alignPosition = horizontal ? 0.44 : settings.lyricsFocusPosition
            config.showTranslation = settings.showLyricsTranslation
            config.showRomanization = settings.lyricsAnnotation == .romaji
            config.showRuby = settings.lyricsAnnotation == .furigana
        }
        config.highlightMode = .smooth
        config.lineTimingOnly = lineTimingOnly
        return config
    }

    private func relaxHorizontalDrag() {
        for case let pan as UIPanGestureRecognizer in lyricsView.gestureRecognizers ?? [] {
            pan.delegate = panGate
        }
    }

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
        if !chromeIsHidden {
            let height = lyricsView.bounds.height
            if height > 1 { visibleAlignHeight = height }
        }
        lyricsView.focusReferenceHeight = visibleAlignHeight
        let now = ContinuousClock.now
        let time = player.livePlaybackTime + installedTTMLShift
        if abs(time - lastPushedTime) > 0.01 {
            lastPushedTime = time
            lastAdvanceAt = now
        }
        let stalled = player.isPlaying && (now - lastAdvanceAt) > .milliseconds(500)
        let playing = player.isPlaying && !stalled
        if cascadeSeekPending, now > cascadeSeekDeadline {
            cascadeSeekPending = false
        }
        let drift = abs(time - lyricsView.currentMediaTime)
        if lyricsView.isFollowing, drift > (cascadeSeekPending ? 0.2 : 1.0) {
            cascadeSeekPending = false
            _ = lyricsView.synchronize(time: time, playing: playing, seek: true, motion: .cascade)
        }
        _ = lyricsView.synchronize(time: time, playing: playing)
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

    func forceRedraw() {
        guard lyricsView.document?.groups.isEmpty == false else { return }
        lyricsView.setNeedsLayout()
        lyricsView.layoutIfNeeded()
        lyricsView.refreshLayout()
    }

    func setChromeHidden(_ hidden: Bool) {
        chromeIsHidden = hidden
        if !hidden { applyAppearance() }
    }

    func hardReset() {
        installedLyrics = nil
        installedTTML = nil
        installedTTMLSource = nil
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
        ttml source: TTMLPresentation? = nil,
        duration: TimeInterval,
        force: Bool = false
    ) {
        lastReloadInputs = (lyrics, source, duration)
        let currentID = PlayerService.shared.currentTrack?.id
        let owned = PlayerService.shared.lyricsTrackID == currentID
        guard owned else {
            installedLyrics = nil
            installedTTML = nil
            installedTTMLSource = nil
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

        // TTML 只在来源变化时才转换（新版文档 → 旧版文档），避免每次
        // SwiftUI 刷新都整份重建。所有权校验通过后再做，避免把不归属
        // 当前歌曲的文档转换一遍。
        let ttml: LegacyTTMLPresentation?
        if let source {
            if let cached = installedTTMLSource, cached == source, let existing = installedTTML {
                ttml = existing
            } else {
                ttml = LegacyTTMLBridge.convert(source.document, shift: source.shift)
            }
        } else {
            ttml = nil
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
        else { return }

        let wasEmpty = installedLyrics == nil
        installedLyrics = lyrics
        installedTTML = ttml
        installedTTMLSource = source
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

        let document: LegacyLyricsDocument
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

        lyricsView.install(document: document, time: time, playing: playing)
        if documentChanged {
            lyricsView.setNeedsLayout()
            lyricsView.layoutIfNeeded()
            lyricsView.refreshLayout()
        }
    }

    private static func document(
        from parsed: ParsedLyrics,
        duration: TimeInterval,
        verbatim: Bool,
        translation: Bool
    ) -> LegacyLyricsDocument {
        var groups: [LegacyLyricGroup] = []
        groups.reserveCapacity(parsed.lines.count)
        let hasAnyWordTiming = parsed.lines.contains { ($0.words?.count ?? 0) > 1 }

        for (index, line) in parsed.lines.enumerated() {
            let start = line.time
            let lastWordEnd = line.words?.last?.end ?? start
            let end = max(line.end, lastWordEnd, start + 0.25)
            let range = LegacyLyricRange(start, end)

            var words: [LegacyLyricWord] = []
            if verbatim, let timed = line.words, timed.count > 1 {
                words.reserveCapacity(timed.count)
                for (wordIndex, word) in timed.enumerated() {
                    words.append(
                        LegacyLyricWord(
                            id: "\(index)-\(wordIndex)",
                            text: word.text,
                            range: LegacyLyricRange(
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
                    LegacyLyricWord(
                        id: "\(index)-\(offset)",
                        text: String(character),
                        range: LegacyLyricRange(
                            start + step * Double(offset),
                            start + step * Double(offset + 1)
                        )
                    )
                }
            } else {
                words = [
                    LegacyLyricWord(
                        id: "\(index)",
                        text: line.text,
                        range: LegacyLyricRange(start, end))
                ]
            }

            var translations: [LegacyLyricTextLayer] = []
            if translation, let text = line.translation, !text.isEmpty {
                translations.append(
                    LegacyLyricTextLayer(language: "zh-Hans", text: text)
                )
            }

            var romanizations: [LegacyLyricTextLayer] = []
            if let romaji = line.romaji, !romaji.isEmpty {
                romanizations.append(
                    LegacyLyricTextLayer(language: "romaji", text: romaji)
                )
            }

            let main = LegacyLyricLine(
                id: "line-\(index)",
                range: range,
                words: words,
                translations: translations,
                romanizations: romanizations,
                isWordTimed: words.count > 1
            )
            groups.append(LegacyLyricGroup(main: main))
        }

        return LegacyLyricsDocument(
            groups: groups,
            title: "",
            duration: duration,
            diagnostics: [],
            timingMode: .word
        )
    }
}

/// 把新版 `LyricsDocument` 转成旧版 `LegacyLyricsDocument`（TTML 走这条路）。
@MainActor
enum LegacyTTMLBridge {
    static func convert(_ document: MelismaKit.LyricsDocument, shift: TimeInterval) -> LegacyTTMLPresentation {
        let groups = document.groups.map { group -> LegacyLyricGroup in
            LegacyLyricGroup(
                main: convertLine(group.main),
                background: group.background.map(convertLine)
            )
        }
        let converted = LegacyLyricsDocument(
            groups: groups,
            title: document.title ?? "",
            duration: document.mediaDuration ?? 0,
            diagnostics: document.diagnostics.map(\.message),
            timingMode: document.effectiveTimingMode == .word ? .word : .line
        )
        return LegacyTTMLPresentation(document: converted, shift: shift)
    }

    private static func convertLine(_ line: MelismaKit.LyricLine) -> LegacyLyricLine {
        LegacyLyricLine(
            id: line.sourceID ?? "",
            range: convertRange(line.range),
            words: line.words.map { word in
                LegacyLyricWord(
                    id: word.sourceID ?? "",
                    text: word.text,
                    range: convertRange(word.range),
                    ruby: word.ruby.map { LegacyRubySyllable(text: $0.text, range: convertRange($0.range)) },
                    romanization: word.romanization,
                    obscene: word.isObscene,
                    emptyBeat: word.emptyBeat
                )
            },
            translations: line.translations.map { layer in
                LegacyLyricTextLayer(language: layer.language, text: layer.text)
            },
            romanizations: line.romanizations.map { layer in
                LegacyLyricTextLayer(language: layer.language, text: layer.text)
            },
            isWordTimed: line.isWordTimed,
            isBackground: line.isBackground,
            isDuet: line.isDuet,
            agent: line.agent,
            language: line.language,
            songPart: line.songPart,
            blockIndex: line.blockIndex
        )
    }

    private static func convertRange(_ range: MelismaKit.LyricRange) -> LegacyLyricRange {
        LegacyLyricRange(range.start, max(range.end ?? range.start, range.start))
    }
}

struct LegacyTTMLPresentation: Equatable {
    let document: LegacyLyricsDocument
    let shift: TimeInterval
}

@MainActor
private struct MelismaLegacyViewRepresentable: UIViewRepresentable {
    let view: LegacyLyricsView
    let onUpdate: (LegacyLyricsView) -> Void

    func makeUIView(context: Context) -> LegacyLyricsView { view }

    func updateUIView(_ uiView: LegacyLyricsView, context: Context) {
        onUpdate(uiView)
    }
}

struct MelismaLegacySurface: View {
    @ObservedObject var model: MelismaLegacyModel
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
        MelismaLegacyViewRepresentable(view: model.lyricsView) { [model] _ in
            model.reload(
                player.lyrics,
                ttml: player.lyricTTML,
                duration: player.duration)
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

private final class LegacyVerticalPanGate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.y) >= abs(velocity.x)
    }
}
#endif
