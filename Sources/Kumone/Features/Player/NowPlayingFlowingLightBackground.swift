import SwiftUI

/// 播放页背景样式。默认保持原来的封面渐变，用户可在设置里切到
/// MeloX 同款的流动光影；切换入口和音质一样是 Picker。
enum PlayerBackgroundStyle: String, CaseIterable, Identifiable {
    case artworkGradient
    case flowingLight
    /// 上游 MelismaKit 1.0 的 Metal 流体背景：封面取色进流体网格，
    /// 切歌交叉淡入，暂停自动停渲染。
    case fluidArtwork

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .artworkGradient: return String(localized: "封面渐变")
        case .flowingLight: return String(localized: "流动光影")
        case .fluidArtwork: return String(localized: "封面流体")
        }
    }
}

/// MeloX 的流动光影背景移植版：封面取色 → 3×3 MeshGradient 缓慢漂移，
/// 再叠两团 screen 混合的光和一层节奏暗角。所有运动都由 TimelineView
/// 驱动，暂停时整块冻结，不额外跑定时器。
struct NowPlayingFlowingLightBackground: View {
    let colors: ArtworkColors
    let songID: Int
    let isPlaying: Bool
    /// 当前曲目的重拍时间轴（秒）。空时不脉冲。
    var beatGrid: [TimeInterval] = []
    /// 播放器发布的播放位置，用来把墙钟映射回媒体时间。
    var progress: TimeInterval = 0
    var showsVignette: Bool = false
    /// 暗角强度倍率：0.6 弱 / 1 中（原效果）/ 1.5 强。
    var vignetteIntensity: Double = 1

    @State private var motionField = FlowingLightMotionField(songID: 0)
    /// 媒体时钟锚点：最近一次收到的 progress 与当时的墙钟。
    @State private var anchor = BeatAnchor(media: 0, wall: 0)

    private struct BeatAnchor {
        var media: Double
        var wall: Double
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let field = motionField.songID == songID
                ? motionField
                : FlowingLightMotionField(songID: songID)

            TimelineView(
                .animation(
                    minimumInterval: 1.0 / 30.0,
                    paused: !isPlaying
                )
            ) { context in
                let phase = context.date.timeIntervalSinceReferenceDate
                let media = anchor.media + (isPlaying ? phase - anchor.wall : 0)
                ZStack {
                    MeshGradient(
                        width: 3,
                        height: 3,
                        points: meshPoints(at: phase, motion: field),
                        colors: meshColors
                    )
                    .scaleEffect(1.04)

                    flowingLightFields(
                        size: size,
                        at: phase,
                        motion: field
                    )

                    NowPlayingRhythmicVignette(
                        size: size,
                        pulse: showsVignette ? Self.beatPulse(beatGrid, at: media) : 0,
                        intensity: vignetteIntensity
                    )
                }
                .frame(width: size.width, height: size.height)
                .clipped()
                .drawingGroup(opaque: true)
            }
            .onChange(of: songID) { _, id in
                motionField = FlowingLightMotionField(songID: id)
                anchor = BeatAnchor(media: progress, wall: Date().timeIntervalSinceReferenceDate)
            }
            .onChange(of: progress) { _, value in
                anchor = BeatAnchor(media: value, wall: Date().timeIntervalSinceReferenceDate)
            }
            .onChange(of: isPlaying) { _, _ in
                // 暂停后墙钟不再前进：把锚点改到当前位置，恢复时不会跳。
                anchor = BeatAnchor(media: progress, wall: Date().timeIntervalSinceReferenceDate)
            }
            .onAppear {
                if motionField.songID != songID {
                    motionField = FlowingLightMotionField(songID: songID)
                }
                anchor = BeatAnchor(media: progress, wall: Date().timeIntervalSinceReferenceDate)
            }
        }
        .ignoresSafeArea()
    }

    private var meshColors: [Color] {
        // 封面 3×3 分区色已经按 MeloX 的规则压暗、提饱和，直接铺进
        // MeshGradient 就是那块「会流动」的底色；取色失败时才退回双色。
        if colors.flowing.count == 9 {
            return colors.flowing.map {
                Color(red: $0.x, green: $0.y, blue: $0.z)
            }
        }
        let primary = colors.primary
        let secondary = colors.secondary
        return [
            primary.mix(with: .black, by: 0.34),
            primary.mix(with: .white, by: 0.16),
            secondary.mix(with: .black, by: 0.28),
            primary.mix(with: .black, by: 0.14),
            primary.mix(with: .white, by: 0.10),
            secondary.mix(with: .black, by: 0.12),
            secondary.mix(with: .black, by: 0.46),
            secondary.mix(with: .white, by: 0.12),
            secondary.mix(with: .black, by: 0.56),
        ]
    }

    private func meshPoints(
        at phase: Double,
        motion: FlowingLightMotionField
    ) -> [SIMD2<Float>] {
        let travel = 0.85
        let speed = 0.32
        let t = phase * speed

        let topX = bounded(0.5 + motion.value(at: t, channel: 0) * 0.14 * travel)
        let leftY = bounded(0.5 + motion.value(at: t, channel: 1) * 0.13 * travel)
        let centerX = bounded(0.5 + motion.value(at: t, channel: 2) * 0.18 * travel)
        let centerY = bounded(0.5 + motion.value(at: t, channel: 3) * 0.18 * travel)
        let rightY = bounded(0.5 + motion.value(at: t, channel: 4) * 0.14 * travel)
        let bottomX = bounded(0.5 + motion.value(at: t, channel: 5) * 0.15 * travel)

        return [
            SIMD2(0, 0),
            SIMD2(topX, 0),
            SIMD2(1, 0),
            SIMD2(0, leftY),
            SIMD2(centerX, centerY),
            SIMD2(1, rightY),
            SIMD2(0, 1),
            SIMD2(bottomX, 1),
            SIMD2(1, 1),
        ]
    }

    private func bounded(_ value: Double) -> Float {
        Float(min(max(value, 0.16), 0.84))
    }

    /// 离上一个重拍越近越强（0–1），0.30 秒内线性衰减。
    private static func beatPulse(_ grid: [TimeInterval], at time: TimeInterval) -> Double {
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

    private func flowingLightFields(
        size: CGSize,
        at phase: Double,
        motion: FlowingLightMotionField
    ) -> some View {
        let t = phase * 0.36
        let primaryCenter = unitPoint(
            x: 0.50 + motion.value(at: t, channel: 6) * 0.26,
            y: 0.38 + motion.value(at: t, channel: 7) * 0.20
        )
        let secondaryCenter = unitPoint(
            x: 0.50 + motion.value(at: t, channel: 8) * 0.27,
            y: 0.62 + motion.value(at: t, channel: 9) * 0.21
        )
        let shadowCenter = unitPoint(
            x: 0.50 + motion.value(at: t, channel: 10) * 0.30,
            y: 0.52 + motion.value(at: t, channel: 11) * 0.24
        )

        return NowPlayingFlowingLightFields(
            size: size,
            primaryCenter: primaryCenter,
            secondaryCenter: secondaryCenter,
            shadowCenter: shadowCenter,
            luminousColor: Color(
                red: colors.luminous.x,
                green: colors.luminous.y,
                blue: colors.luminous.z),
            secondaryColor: colors.secondary
        )
    }

    private func unitPoint(x: Double, y: Double) -> UnitPoint {
        UnitPoint(
            x: min(max(x, -0.5), 1.5),
            y: min(max(y, -0.5), 1.5)
        )
    }
}

// MARK: - 光影层

private struct NowPlayingFlowingLightFields: View {
    let size: CGSize
    let primaryCenter: UnitPoint
    let secondaryCenter: UnitPoint
    let shadowCenter: UnitPoint
    let luminousColor: Color
    let secondaryColor: Color

    var body: some View {
        let radius = max(size.width, size.height, 1)
        ZStack {
            RadialGradient(
                stops: [
                    .init(color: luminousColor.opacity(0.46), location: 0),
                    .init(color: luminousColor.opacity(0.17), location: 0.28),
                    .init(color: luminousColor.opacity(0.06), location: 0.60),
                    .init(color: .clear, location: 0.86),
                ],
                center: primaryCenter,
                startRadius: 0,
                endRadius: radius * 0.92
            )
            .blendMode(.screen)
            .opacity(0.30)

            RadialGradient(
                stops: [
                    .init(color: .white.opacity(0.13), location: 0),
                    .init(color: secondaryColor.opacity(0.12), location: 0.30),
                    .init(color: secondaryColor.opacity(0.04), location: 0.62),
                    .init(color: .clear, location: 0.88),
                ],
                center: secondaryCenter,
                startRadius: 0,
                endRadius: radius * 0.82
            )
            .blendMode(.screen)
            .opacity(0.24)

            RadialGradient(
                stops: [
                    .init(color: .black.opacity(0.52), location: 0),
                    .init(color: .black.opacity(0.16), location: 0.34),
                    .init(color: .black.opacity(0.04), location: 0.66),
                    .init(color: .clear, location: 0.88),
                ],
                center: shadowCenter,
                startRadius: 0,
                endRadius: radius * 0.78
            )
            .blendMode(.multiply)
            .opacity(0.55)
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct NowPlayingRhythmicVignette: View {
    let size: CGSize
    let pulse: Double
    /// 底子与脉冲共用的倍率，1 为原来的中等强度。
    var intensity: Double = 1

    var body: some View {
        let clampedPulse = min(max(pulse, 0), 1)
        let radius = hypot(max(size.width, 1), max(size.height, 1)) * 0.50
        let amount = min(max(intensity, 0), 2)
        let alpha: (Double) -> Double = { value in min(1, value * amount) }

        RadialGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(
                    color: .black.opacity(alpha(0.02 + clampedPulse * 0.018)),
                    location: 0.52 - clampedPulse * 0.02
                ),
                .init(
                    color: .black.opacity(alpha(0.12 + clampedPulse * 0.06)),
                    location: 0.78 - clampedPulse * 0.035
                ),
                .init(
                    color: .black.opacity(alpha(0.27 + clampedPulse * 0.10)),
                    location: 1
                ),
            ],
            center: .center,
            startRadius: 0,
            endRadius: radius
        )
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

// MARK: - 运动场

/// 由歌曲 ID 决定相位的确定性运动场：同一首歌每次进入画面轨迹一致，
/// 切歌换一组频率，不会出现「同一套光来回跑」的重复感。
private struct FlowingLightMotionField: Equatable, Sendable {
    private static let channelCount = 13

    private struct ChannelParameters: Equatable, Sendable {
        let firstFrequency: Double
        let secondFrequency: Double
        let thirdFrequency: Double
        let firstPhase: Double
        let secondPhase: Double
        let thirdPhase: Double
    }

    let songID: Int
    private let seed: UInt64
    private let channels: [ChannelParameters]

    init(songID: Int) {
        self.songID = songID
        let seed = UInt64(bitPattern: Int64(songID))
        self.seed = seed
        self.channels = (0..<Self.channelCount).map { channel in
            Self.makeChannelParameters(seed: seed, channel: channel)
        }
    }

    func value(at phase: Double, channel: Int) -> Double {
        let params: ChannelParameters
        if channels.indices.contains(channel) {
            params = channels[channel]
        } else {
            params = Self.makeChannelParameters(seed: seed, channel: channel)
        }
        return sin(phase * params.firstFrequency + params.firstPhase) * 0.54
            + sin(phase * params.secondFrequency + params.secondPhase) * 0.29
            + cos(phase * params.thirdFrequency + params.thirdPhase) * 0.17
    }

    private static func makeChannelParameters(
        seed: UInt64,
        channel: Int
    ) -> ChannelParameters {
        ChannelParameters(
            firstFrequency: 0.42 + random(seed: seed, channel: channel * 7) * 0.24,
            secondFrequency: 0.83 + random(seed: seed, channel: channel * 7 + 1) * 0.38,
            thirdFrequency: 1.37 + random(seed: seed, channel: channel * 7 + 2) * 0.54,
            firstPhase: random(seed: seed, channel: channel * 7 + 3) * .pi * 2,
            secondPhase: random(seed: seed, channel: channel * 7 + 4) * .pi * 2,
            thirdPhase: random(seed: seed, channel: channel * 7 + 5) * .pi * 2
        )
    }

    private static func random(seed: UInt64, channel: Int) -> Double {
        var value = seed
            &+ UInt64(truncatingIfNeeded: channel)
            &* 0x9E37_79B9_7F4A_7C15
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return Double(value & 0x001F_FFFF_FFFF_FFFF) / Double(0x001F_FFFF_FFFF_FFFF)
    }
}
