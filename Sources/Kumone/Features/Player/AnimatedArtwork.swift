import AVFoundation
import Combine
import SwiftUI

///
@MainActor
final class MotionCoverController: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case ready
        case failed
    }

    @Published private(set) var phase: Phase = .idle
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
            let url = await MotionCoverService.shared.resolve(track: track)
            guard let self, self.currentTrackID == id else { return }
            guard let url else {
                self.phase = .failed
                return
            }
            self.mount(url: url)
        }
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        cancelShow()
        if visible {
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

    private func mount(url: URL) {
        let item = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = true
        avPlayer = newPlayer

        statusObserver?.cancel()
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
        }

        if item.status == .readyToPlay {
            phase = .ready
            if isVisible { scheduleShow() }
        }
    }

    private func scheduleShow() {
        cancelShow()
        showTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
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

struct AnimatedArtwork: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var settings = SettingsManager.shared
    @StateObject private var controller = MotionCoverController()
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
        override func makeBackingLayer() -> CALayer {
            let layer = AVPlayerLayer()
            layer.videoGravity = .resizeAspectFill
            return layer
        }
    }

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.wantsLayer = true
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
