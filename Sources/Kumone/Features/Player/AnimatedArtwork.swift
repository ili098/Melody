import AVFoundation
import Combine
import SwiftUI

/// 动态封面播放控制器。
///
/// 线程规划：解析与下载全部在 `MotionCoverService`（actor，后台执行），
/// 这里只在主线程持有 `AVPlayer`；视频画面由 `AVPlayerLayer` 走 GPU
/// 合成，不参与 SwiftUI 重绘，不会拖累界面动画掉帧。
/// 可见性：只有大封面状态（`isActive`）才显示并播放；离开立即隐藏并
/// 暂停解码，回到大封面 1 秒后再恢复，避免翻页时视频反复闪烁。
@MainActor
final class MotionCoverController: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case ready
        case failed
    }

    @Published private(set) var phase: Phase = .idle
    /// 视频层是否可见（`isVisible` 成立后延迟 1 秒才置真）
    @Published private(set) var showsVideo = false

    private(set) var avPlayer: AVPlayer?
    private var currentTrackID: Int?
    private var isVisible = false
    private var showTask: Task<Void, Never>?
    private var statusObserver: AnyCancellable?
    private var endObserver: NSObjectProtocol?

    func update(track: Track?, enabled: Bool) {
        guard enabled else {
            reset()
            return
        }
        guard let track, track.id != currentTrackID else { return }
        currentTrackID = track.id
        phase = .loading
        cancelShow()
        let id = track.id
        Task { [weak self] in
            // 解析与下载在后台 actor；迟到结果按 trackID 丢弃
            let url = await MotionCoverService.shared.resolve(track: track)
            guard let self, self.currentTrackID == id else { return }
            guard let url else {
                self.phase = .failed
                return
            }
            self.mount(fileURL: url)
        }
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        cancelShow()
        if visible {
            // 回到大封面：1 秒后再恢复，防止翻页动画期间视频闪现
            guard phase == .ready else { return }
            scheduleShow()
        } else {
            showsVideo = false
            avPlayer?.pause()
        }
    }

    func reset() {
        cancelShow()
        currentTrackID = nil
        isVisible = false
        showsVideo = false
        phase = .idle
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
        statusObserver?.cancel()
        statusObserver = nil
        avPlayer?.pause()
        avPlayer = nil
    }

    private func mount(fileURL: URL) {
        let item = AVPlayerItem(url: fileURL)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = true
        avPlayer = newPlayer

        statusObserver?.cancel()
        // KVO 回调线程不保证主线程，先切回主线程再碰 UI 状态
        statusObserver = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch status {
                    case .readyToPlay:
                        if self.phase != .ready {
                            self.phase = .ready
                            if self.isVisible { self.scheduleShow() }
                        }
                    case .failed:
                        // 解码失败：保持静态封面，等切歌重试
                        self.phase = .failed
                        self.showsVideo = false
                    default:
                        break
                    }
                }
            }

        if endObserver == nil {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
            ) { [weak self] note in
                guard let item = note.object as? AVPlayerItem,
                      self?.avPlayer?.currentItem == item else { return }
                self?.avPlayer?.seek(to: .zero)
                self?.avPlayer?.play()
            }
            // 循环依赖播放结束通知回卷；结束后 AVPlayer 自动停在末尾，
            // 通知里 seek 到 0 再 play 即可无缝衔接。
        }

        // 缓存命中时已经 ready：挂上就能安排显示
        if item.status == .readyToPlay {
            phase = .ready
            if isVisible { scheduleShow() }
        }
    }

    private func scheduleShow() {
        cancelShow()
        showTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            guard let self, self.isVisible, self.phase == .ready else { return }
            self.showsVideo = true
            self.avPlayer?.play()
        }
    }

    private func cancelShow() {
        showTask?.cancel()
        showTask = nil
    }
}

/// 动态封面视频层。静态封面打底，视频淡入盖上去；失败或关闭时只剩静态图。
struct AnimatedArtwork: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var settings = SettingsManager.shared
    @StateObject private var controller = MotionCoverController()
    /// 是否处于「可以显示视频」的状态：沉浸竖屏的大封面。歌词页、
    /// 缩小封面等状态传 false，视频立即隐藏并暂停解码。
    var isActive: Bool = true
    var cornerRadius: CGFloat = 18

    var body: some View {
        Group {
            if controller.showsVideo, let player = controller.avPlayer {
                MotionCoverVideoLayer(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                Color.clear
            }
        }
        .animation(.easeIn(duration: 0.35), value: controller.showsVideo)
        .onAppear {
            controller.update(track: player.currentTrack, enabled: settings.animatedArtwork)
            controller.setVisible(isActive)
        }
        .onDisappear {
            // 播放页收起：暂停解码，省电防发热；回来 onAppear 恢复
            controller.setVisible(false)
        }
        .onChange(of: player.currentTrack?.id) { _ in
            controller.update(track: player.currentTrack, enabled: settings.animatedArtwork)
            controller.setVisible(isActive)
        }
        .onChange(of: settings.animatedArtwork) { enabled in
            controller.update(track: player.currentTrack, enabled: enabled)
            controller.setVisible(isActive)
        }
        .onChange(of: isActive) { active in
            controller.setVisible(active)
        }
    }
}

#if os(iOS)
struct MotionCoverVideoLayer: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        (view.layer as? AVPlayerLayer)?.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: LayerView, context: Context) {
        let layer = uiView.layer as? AVPlayerLayer
        if layer?.player !== player { layer?.player = player }
        layer?.videoGravity = .resizeAspectFill
    }
}
#else
struct MotionCoverVideoLayer: NSViewRepresentable {
    let player: AVPlayer

    final class LayerView: NSView {
        // AppKit 没有 layerClass：自定义 backing layer 走 makeBackingLayer
        override func makeBackingLayer() -> CALayer {
            let layer = AVPlayerLayer()
            layer.videoGravity = .resizeAspectFill
            return layer
        }
        override var wantsLayer: Bool { true }
    }

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        (view.layer as? AVPlayerLayer)?.player = player
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) {
        let layer = view.layer as? AVPlayerLayer
        if layer?.player !== player { layer?.player = player }
        layer?.videoGravity = .resizeAspectFill
    }
}
#endif
