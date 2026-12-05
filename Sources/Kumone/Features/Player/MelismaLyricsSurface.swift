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
    /// 上一次装载的是哪首歌。切歌时 currentTrack 与 lyrics 会各自发布一次，
    /// 两次都走 reload 会让同一份文档装两遍，旧图层叠在新图层下面就是鬼影。
    private var installedTrackKey: String?

    /// MelismaKit 自带的 pan 只用来纵向浏览歌词，但它会把手势全部吃掉，
    /// 外层「左滑看评论」的 TabView 就再也收不到水平拖动。用一个 delegate
    /// 把水平方向的 pan 放回给分页器。
    private let panGate = VerticalPanGate()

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
        config.motion.blurRadius = 1.0
        config.motion.maximumBlurRadius = 2.0
        // 模糊行是烘焙位图，iOS 上每帧只烘一行。半径如果按 0.2 秒渐变，
        // 换句时几行会连续重烘、旧位图又以 0.2 秒淡出——两层叠在一起就是
        // 偶发的鬼影。直接跳到目标半径，每行一次烘完，不留中间态。
        config.motion.blurTransition = 0
        // 0 = 跟随屏幕刷新率（ProMotion 120Hz 跑满，普通屏 60）。
        // Info.plist 里的 CADisableMinimumFrameDurationOnPhone 已打开，
        // 系统才会把帧率上限放开到 120。
        config.fpsCap = 0
        lyricsView.configuration = config
        lyricsView.automaticDisplayUpdates = true
        relaxHorizontalDrag()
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
        guard cancellables.isEmpty else { return }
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
    }

    /// 只喂采样，不做插值。`isAudiblyPlaying` 才是「有没有声音」，
    /// 不是用户按没按过播放键。
    private func push(_ player: PlayerService) {
        _ = lyricsView.synchronize(
            time: player.livePlaybackTime,
            playing: player.isAudiblyPlaying
        )
    }

    func unbind() {
        cancellables.removeAll()
    }

    /// 歌词、时长或显示选项变化时才重建文档；其余时候只让时钟推进。
    func reload(_ lyrics: ParsedLyrics?, duration: TimeInterval, force: Bool = false) {
        let verbatim = SettingsManager.shared.verbatimLyrics
        let translation = SettingsManager.shared.showLyricsTranslation
        let trackKey = PlayerService.shared.currentTrack.map { "\($0.id)" } ?? ""
        let trackChanged = trackKey != installedTrackKey
        // 文档是不是真的换了（不是显示选项变，而是歌词本体变了）。
        let documentChanged = trackChanged || lyrics != installedLyrics

        guard force
            || documentChanged
            || abs(duration - installedDuration) > 0.5
            || verbatim != installedVerbatim
            || translation != installedTranslation
        else { return }

        installedLyrics = lyrics
        installedDuration = duration
        installedVerbatim = verbatim
        installedTranslation = translation
        installedTrackKey = trackKey

        // 一律读实时位置，别用 0.2 秒粗采样，否则装载时先偏一次。
        let time = PlayerService.shared.livePlaybackTime
        let playing = PlayerService.shared.isAudiblyPlaying

        guard let lyrics, !lyrics.isEmpty else {
            lyricsView.clear(time: time, playing: playing)
            return
        }

        // 换歌/换歌词时先清掉旧文档。install 只是换数据源，上一层已经
        // 烘焙好的位图不会自动消失，新旧两套行叠在一起就是换句时的鬼影。
        if documentChanged && installedLyrics != nil {
            lyricsView.clear(time: time, playing: playing)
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
                // 不要 force：页面反复展开/收起时，强制重装会重放入场动画，
                // 看起来像歌词整块「闪一下」。内部会按 trackKey + 歌词内容判重。
                model.reload(player.lyrics, duration: player.duration)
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

/// 只放行纵向拖动的 pan；横向的交还给外层 TabView（歌词 ↔ 评论）。
private final class VerticalPanGate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.y) >= abs(velocity.x)
    }
}
#endif
