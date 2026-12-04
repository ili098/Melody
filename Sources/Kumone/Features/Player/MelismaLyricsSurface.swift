#if os(iOS)
import SwiftUI
import UIKit
import Combine
import MelismaKit
import MelismaKitSwiftUI

/// 沉浸页歌词：把 kumone 已经解析好的歌词直接喂给 MelismaKit 的原生渲染器。
///
/// 不经过 TTML 中转 —— kumone 的 `LyricLine` / `LyricWord` 里本来就带逐字
/// 时间（网易云 `yrc`，没有时由 `LyricsParser.spreadWords` 按字符摊开），
/// 直接映射成 `MelismaKit.LyricsDocument` 即可，省掉一次解析。
@MainActor
final class MelismaLyricsModel: ObservableObject {
    let lyricsView = LyricsView(frame: .zero)

    private var cancellables = Set<AnyCancellable>()
    private var installedLyrics: ParsedLyrics?
    private var installedDuration: TimeInterval = -1
    private var installedVerbatim = true
    private var installedTranslation = true

    var onSeek: ((TimeInterval) -> Void)? {
        didSet {
            lyricsView.onSeek = { [weak self] time in
                self?.onSeek?(time)
            }
        }
    }

    init() {
        var config = LyricsConfiguration()
        // 与原来沉浸页的 26 / 21pt 对齐：MelismaKit 用统一字号 + 内部缩放。
        config.fontSize = 27
        config.fontWeight = 0.6
        // 焦点行压在偏上位置，给下方的翻译和封面留空间。
        config.alignPosition = 0.40
        config.springDuration = 0.5
        config.springBounce = 0.6
        config.showTranslation = true
        config.showRomanization = true
        config.showRuby = true
        config.palette.mainActive = .white
        config.palette.mainInactive = LyricsColor(1, 1, 1, alpha: 0.45)
        config.palette.lineTimingInactive = LyricsColor(1, 1, 1, alpha: 0.45)
        config.palette.translation = LyricsColor(1, 1, 1, alpha: 0.5)
        config.palette.lineTimingSubInactive = LyricsColor(1, 1, 1, alpha: 0.5)
        config.motion.blurRadius = 1.2
        config.motion.maximumBlurRadius = 2.4
        lyricsView.configuration = config
        lyricsView.automaticDisplayUpdates = true
    }

    /// 订阅播放器时钟。MelismaKit 自己会在两次采样之间做有界插值，
    /// 所以这里只是「喂采样」，动画仍由它内部的 display link 驱动。
    func bind(player: PlayerService) {
        guard cancellables.isEmpty else { return }
        player.clock.$progress
            .sink { [weak self, weak player] time in
                guard let self, let player else { return }
                _ = self.lyricsView.synchronize(time: time, playing: player.isPlaying)
            }
            .store(in: &cancellables)
    }

    func unbind() {
        cancellables.removeAll()
    }

    /// 歌词、时长或显示选项变化时才重建文档；其余时候只让时钟推进。
    func reload(_ lyrics: ParsedLyrics?, duration: TimeInterval, force: Bool = false) {
        let verbatim = SettingsManager.shared.verbatimLyrics
        let translation = SettingsManager.shared.showLyricsTranslation

        guard force
            || lyrics != installedLyrics
            || abs(duration - installedDuration) > 0.5
            || verbatim != installedVerbatim
            || translation != installedTranslation
        else { return }

        installedLyrics = lyrics
        installedDuration = duration
        installedVerbatim = verbatim
        installedTranslation = translation

        let time = PlayerService.shared.progress
        let playing = PlayerService.shared.isPlaying

        guard let lyrics, !lyrics.isEmpty else {
            lyricsView.clear(time: time, playing: playing)
            return
        }

        lyricsView.install(
            document: Self.document(
                from: lyrics,
                duration: duration,
                verbatim: verbatim,
                translation: translation
            ),
            time: time,
            playing: playing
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

        for (index, line) in parsed.lines.enumerated() {
            let start = line.time
            let end = max(line.end, start + 0.25)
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
            } else {
                // 关掉逐字或只有行级时间时，整行当作一个词，走行级高亮。
                words = [
                    MelismaKit.LyricWord(id: "\(index)", text: line.text, range: range)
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

        let wordTimed = groups.contains { $0.main.hasEffectiveWordTiming }
        return MelismaKit.LyricsDocument(
            groups: groups,
            title: "",
            duration: duration,
            diagnostics: [],
            timingMode: wordTimed ? .word : .line
        )
    }
}

/// 把 `LyricsView` 挂进 SwiftUI，并在生命周期里维护时钟与文档。
struct MelismaLyricsSurface: View {
    @ObservedObject var model: MelismaLyricsModel
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        MelismaKitViewRepresentable(view: model.lyricsView)
            .background(Color.clear)
            .onAppear {
                model.onSeek = { player.seek(to: $0) }
                model.bind(player: player)
                model.reload(player.lyrics, duration: player.duration, force: true)
            }
            .onDisappear {
                model.unbind()
            }
            .onChange(of: player.currentTrack?.id) { _ in
                model.reload(player.lyrics, duration: player.duration, force: true)
            }
            .onChange(of: player.lyrics) { lyrics in
                model.reload(lyrics, duration: player.duration)
            }
    }
}
#endif
