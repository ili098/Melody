#if os(iOS)
import SwiftUI
import UIKit

/// MeloX 的 Apple Music 背景移植（SwiftUI 版）：整张封面重度模糊后，
/// 按 120 / 70 / 90 秒三个慢周期做漂移和呼吸，压暗 + 提高饱和，
/// 重拍时轻微放大并加深压暗。
///
/// MeloX 原版把同样的运动写进 Metal shader；这里不引 shader，
/// 只用它的时间常数和压暗/饱和规则，渲染成本低，视觉一致。
struct NowPlayingAppleMusicBackdrop: View {
    let artwork: UIImage?
    let isPlaying: Bool
    /// 播放器发布的播放位置，用来把墙钟映射回媒体时间。
    var progress: TimeInterval = 0
    /// 当前曲目的重拍轴（秒）。空时不脉冲。
    var beatGrid: [TimeInterval] = []

    @State private var anchorMedia: Double = 0
    @State private var anchorWall: Double = 0

    var body: some View {
        TimelineView(
            .animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)
        ) { context in
            GeometryReader { proxy in
                let wall = context.date.timeIntervalSinceReferenceDate
                let media = anchorMedia + (isPlaying ? wall - anchorWall : 0)
                let time = wall
                // MeloX `AppleMusicBackdropShader` 的三个旋转周期。
                let phaseA = time * (2 * .pi / 120)
                let phaseB = time * (2 * .pi / 70)
                let phaseC = time * (2 * .pi / 90)
                let pulse = beatPulseAt(media, grid: beatGrid)
                let size = proxy.size

                ZStack {
                    Color.black

                    if let artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .frame(width: size.width, height: size.height)
                            .scaleEffect(1.22 + 0.035 * sin(phaseB) + pulse * 0.018)
                            .offset(
                                x: 26 * cos(phaseA),
                                y: 20 * sin(phaseC)
                            )
                            .blur(radius: 42)
                            .saturation(1.28 + pulse * 0.12)
                    } else {
                        LinearGradient(
                            colors: [.black, Color(white: 0.16)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                    // 和 MeloX 的 blackScrimAlpha 对齐（深色 0.5），
                    // 重拍时再压一点点，让暗角有呼吸感。
                    Color.black.opacity(0.46 + pulse * 0.04)
                }
                .frame(width: size.width, height: size.height)
                .clipped()
            }
        }
        .onChange(of: progress) { _, value in
            anchorMedia = value
            anchorWall = Date().timeIntervalSinceReferenceDate
        }
        .onChange(of: isPlaying) { _, _ in
            anchorMedia = progress
            anchorWall = Date().timeIntervalSinceReferenceDate
        }
        .onAppear {
            anchorMedia = progress
            anchorWall = Date().timeIntervalSinceReferenceDate
        }
    }
}

/// 从重拍轴取「离上一个重拍多近」，0.30 秒内线性衰减。
func beatPulseAt(_ time: TimeInterval, grid: [TimeInterval]) -> Double {
    guard !grid.isEmpty, time.isFinite else { return 0 }
    var low = 0
    var high = grid.count - 1
    var index = -1
    while low <= high {
        let mid = (low + high) / 2
        if grid[mid] <= time {
            index = mid
            low = mid + 1
        } else {
            high = mid - 1
        }
    }
    guard index >= 0 else { return 0 }
    let delta = time - grid[index]
    guard delta >= 0, delta < 0.30 else { return 0 }
    return 1 - delta / 0.30
}
#endif
