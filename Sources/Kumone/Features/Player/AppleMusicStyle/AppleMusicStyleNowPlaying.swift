#if os(iOS)
import SwiftUI

/// Apple Music 风格播放页（移植自 f728743/AppleMusicStylePlayer）。
///
/// 结构照原项目的 `RegularNowPlaying` + `PlayerControls`：
/// 抓手 → 大封面 → 歌名/歌手 → 弹性进度条 → 主控三键 → 音量条 → 底部入口。
/// 数据走 kumone 的 `PlayerService`，通过 `AppleMusicStyleModel` 适配。
struct AppleMusicStyleNowPlaying: View {
    @StateObject private var model: AppleMusicStyleModel
    private let onDismiss: () -> Void

    @State private var dragOffset: CGFloat = 0

    init(player: PlayerService, onDismiss: @escaping () -> Void) {
        _model = StateObject(wrappedValue: AppleMusicStyleModel(player: player))
        self.onDismiss = onDismiss
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let safe = geo.safeAreaInsets

            ZStack {
                AppleMusicStyleBackground(colors: model.backgroundColors)
                    .animation(.easeInOut(duration: 0.5), value: model.track?.id)

                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 40, height: 5)
                        .padding(.top, 10)

                    artwork(size: size)
                        .padding(.top, size.height < 700 ? 12 : 28)

                    Spacer(minLength: 12)

                    controls
                        .padding(.horizontal, 32)
                        .padding(.bottom, max(safe.bottom, 12) + 6)
                }
            }
            .offset(y: dragOffset)
            .contentShape(Rectangle())
            .gesture(dismissGesture(height: size.height))
        }
        .ignoresSafeArea()
        .environmentObject(model)
        .onAppear { model.onAppear() }
        .onChange(of: model.artworkURL) { _ in
            model.refreshColors()
        }
    }

    // MARK: - 封面

    private func artwork(size: CGSize) -> some View {
        let side = min(size.width - 50, size.height * 0.52)
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.08))

            CachedAsyncImage(url: model.artworkURL) {
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.22))
                    .foregroundStyle(Color.white.opacity(0.25))
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .frame(width: side, height: side)
        .shadow(color: Color.black.opacity(0.42), radius: 22, y: 12)
        .scaleEffect(model.isPlaying ? 1 : 0.94)
        .animation(.amsSmooth(duration: 0.4), value: model.isPlaying)
    }

    // MARK: - 控制区

    private var controls: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                AMSMarqueeText(model.title, config: .init(leftFade: 32, rightFade: 32))
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .id(model.title)

                AMSMarqueeText(model.subtitle, config: .init(leftFade: 32, rightFade: 32))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .id(model.subtitle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TimingIndicator(
                spacing: 10,
                progress: Binding(
                    get: { model.progress },
                    set: { model.seek(to: $0) }
                ),
                range: 0...model.duration
            )
            .padding(.top, 10)

            PlayerButtons(spacing: 46)
                .padding(.top, 2)

            AMSVolumeSlider(volume: Binding(
                get: { model.volume },
                set: { model.volume = $0 }
            ))
            .padding(.top, 4)

            footer
                .padding(.top, 12)
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 56) {
            Button {} label: {
                Image(systemName: "quote.bubble").font(.title3)
            }
            Button {} label: {
                Image(systemName: "airpods.gen3").font(.title3)
            }
            Button {} label: {
                Image(systemName: "list.bullet").font(.title3)
            }
        }
        .foregroundStyle(Color.white.opacity(0.8))
        .buttonStyle(.plain)
    }

    // MARK: - 下拉收起

    private func dismissGesture(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let dy = value.translation.height
                dragOffset = dy > 0 ? dy : dy * 0.18
            }
            .onEnded { value in
                let dy = value.translation.height
                let velocity = value.predictedEndTranslation.height
                if dy > height * 0.22 || velocity > height * 0.5 {
                    onDismiss()
                }
                withAnimation(.amsSmooth(duration: 0.28)) {
                    dragOffset = 0
                }
            }
    }
}
#endif
