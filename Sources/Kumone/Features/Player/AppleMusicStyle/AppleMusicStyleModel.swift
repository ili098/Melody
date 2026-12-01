#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// AppleMusicStylePlayer 播放页的适配层。
///
/// 原来这套视图依赖它自己的 `NowPlayingController` / `Media` / `Player`，
/// 这里换成 kumone 的 `PlayerService` + `Track`，只保留视图层的形状：
/// 标题、副标题、封面、进度、播放状态、封面主色。
@MainActor
final class AppleMusicStyleModel: ObservableObject {
    @Published private(set) var colors: [ColorFrequency] = []

    private let player: PlayerService
    private var cancellables = Set<AnyCancellable>()
    private var lastArtwork: URL?
    private var colorTask: Task<Void, Never>?

    init(player: PlayerService) {
        self.player = player
        // 曲目与播放状态
        player.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // 进度由 clock 单独驱动，不会经过 PlayerService 的 objectWillChange
        player.clock.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    // MARK: - 展示数据

    var track: Track? { player.currentTrack }

    var title: String { track?.name ?? "未在播放" }

    var subtitle: String {
        guard let track else { return "云音" }
        return "\(track.artistNames) — \(track.album.name)"
    }

    var artworkURL: URL? { track?.album.picUrl?.resizedImageURL(600) }

    var isPlaying: Bool { player.isPlaying }

    var isBuffering: Bool { player.isBuffering }

    var duration: Double { max(player.duration, 1) }

    var progress: Double { min(max(player.progress, 0), duration) }

    var remaining: Double { max(duration - progress, 0) }

    var playPauseButton: ButtonType { isPlaying ? .pause : .play }

    var backwardButton: ButtonType { .backward }

    var forwardButton: ButtonType { .forward }

    /// 没有封面色时用一组中性色兜底，避免背景纯黑。
    var backgroundColors: [Color] {
        if colors.isEmpty {
            return [
                Color(red: 0.16, green: 0.17, blue: 0.22),
                Color(red: 0.09, green: 0.10, blue: 0.14),
                Color(red: 0.05, green: 0.05, blue: 0.07),
            ]
        }
        return colors.prefix(5).map { Color($0.color) }
    }

    // MARK: - 操作

    func onPlayPause() { player.togglePlayPause() }

    func onForward() { player.next() }

    func onBackward() { player.previous() }

    func seek(to value: Double) {
        player.seek(to: min(max(value, 0), duration))
    }

    var volume: Double {
        get { Double(player.volume) }
        set { player.volume = Float(min(max(newValue, 0), 1)) }
    }

    // MARK: - 封面主色

    func onAppear() {
        refreshColors()
    }

    func refreshColors() {
        guard let url = artworkURL else { return }
        guard url != lastArtwork else { return }
        lastArtwork = url
        colorTask?.cancel()
        colorTask = Task { [weak self] in
            var image: UIImage?
            if let cached = ImageCache.shared.cachedImage(for: url) {
                image = cached
            } else if let (data, _) = try? await URLSession.shared.data(from: url) {
                image = UIImage(data: data)
            }
            guard !Task.isCancelled, let self, let image else { return }
            let frequencies = image.dominantColorFrequencies(with: .high) ?? []
            if !frequencies.isEmpty {
                self.colors = frequencies
            }
        }
    }
}
#endif
