#if os(iOS)
import SwiftUI
import UIKit

/// MeloX 的 Apple Music 背景：封面网格被三轴慢速旋转重采样，
/// 叠加旋转层、压暗、对比和饱和，整段在 GPU 上跑（Metal shader）。
///
/// 与 MeloX 的差异只有音频频谱：我们没有实时频谱，改把「重拍」脉冲
/// 喂进同一个 `motionParams` 槽位，重拍时轻微放大、提对比和饱和。
struct NowPlayingAppleMusicBackdrop: View {
    let artwork: UIImage?
    let isPlaying: Bool
    var progress: TimeInterval = 0
    var beatGrid: [TimeInterval] = []

    @State private var anchorMedia: Double = 0
    @State private var anchorWall: Double = 0

    var body: some View {
        TimelineView(
            .animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)
        ) { context in
            GeometryReader { proxy in
                let wall = context.date.timeIntervalSinceReferenceDate
                let media = anchorMedia + (isPlaying ? wall - anchorWall : 0)
                let size = proxy.size

                if let artwork {
                    let shader = AppleMusicBackdropRenderer.shader(
                        artwork: Image(uiImage: artwork),
                        size: size,
                        time: wall,
                        pulse: beatPulseAt(media, grid: beatGrid)
                    )
                    Color.white
                        .colorEffect(shader)
                        .frame(width: size.width, height: size.height)
                } else {
                    LinearGradient(
                        colors: [.black, Color(white: 0.16)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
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

enum AppleMusicBackdropRenderer {
    /// 参数取自 MeloX `AppleMusicBackdropShader`:三个旋转周期 120 / 70 / 90 秒，
    /// 以及 warp 的 3.5 秒周期。
    static func shader(
        artwork: Image,
        size: CGSize,
        time: TimeInterval,
        pulse: Double
    ) -> Shader {
        func cosSin(period: Double) -> (Float, Float) {
            let angle = time.truncatingRemainder(dividingBy: period) / period * 2 * .pi
            return (Float(cos(angle)), Float(sin(angle)))
        }

        let (cos0, sin0) = cosSin(period: 120)
        let (cos1, sin1) = cosSin(period: 70)
        let (cos2, sin2) = cosSin(period: 90)

        let kick = min(max(pulse, 0), 1)
        let audioScale = 1.0 + kick * 0.18
        let inverseAudioScale = Float(1.0 / max(audioScale, 0.001))
        let contrast = Float(1.0 + kick * 0.08)
        let saturation = Float(1.32 + kick * 0.16)

        let warpPeriod = 2 * .pi * 3.5
        let warpPhase = time.truncatingRemainder(dividingBy: warpPeriod) / 3.5
        let warpMix = Float((sin(warpPhase) + 1.0) * 0.5)

        return ShaderLibrary.appleMusicBackdropCombined(
            .float2(size),
            .image(artwork),
            .float4(cos0, sin0, cos1, sin1),
            .float2(cos2, sin2),
            .float4(inverseAudioScale, contrast, saturation, warpMix),
            // blackScrim / pinchMix / meshIndex / 保留位
            .float4(0.5, 1, 0, 0)
        )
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
