import CoreGraphics
import SwiftUI

#if os(iOS)
import UIKit
#endif

/// Dominant-color extraction for artwork-driven backgrounds
/// (kaset's ColorExtractor approach: tiny bitmap, saturation-weighted averages).
struct ArtworkColors: Equatable {
    var primary: Color
    var secondary: Color
    /// 3×3 的流动光影调色板（已按 MeloX 的方式压暗、提饱和）。
    var flowing: [SIMD3<Double>] = []
    /// 光斑用的高亮色。
    var luminous: SIMD3<Double> = SIMD3(0.55, 0.70, 1.0)

    static let fallback = ArtworkColors(
        primary: Color(red: 0.16, green: 0.16, blue: 0.20),
        secondary: Color(red: 0.09, green: 0.09, blue: 0.12)
    )
}

enum ArtworkPalette {
    private static var cache: [String: ArtworkColors] = [:]

    @MainActor
    static func extract(from image: PlatformImage, cacheKey: String) -> ArtworkColors {
        if let cached = cache[cacheKey] {
            return cached
        }
        let colors = compute(from: image)
        if cache.count > 200 { cache.removeAll() }
        cache[cacheKey] = colors
        return colors
    }

    /// 取色要先把整张封面解成 10×10 位图，这一步在主线程上会卡一帧。
    /// 放到后台线程算，结果再回主线程写缓存。
    @MainActor
    static func extractAsync(from image: PlatformImage, cacheKey: String) async -> ArtworkColors {
        if let cached = cache[cacheKey] { return cached }
        let colors = await Task.detached(priority: .userInitiated) {
            compute(from: image)
        }.value
        if cache.count > 200 { cache.removeAll() }
        cache[cacheKey] = colors
        return colors
    }

    private static func compute(from image: PlatformImage) -> ArtworkColors {
        guard let cgImage = image.cgImageRef else { return .fallback }
        let size = 10
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * size
        let bitsPerComponent = 8
        var rawData = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &rawData,
            width: size,
            height: size,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return .fallback }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        // 3×3 分块取平均，喂给流动光影的 MeshGradient。MeloX 用的是同一
        // 套分区方式，整张封面参与取色，背景才会随封面「流动」而不是两块纯色。
        var grid = [SIMD3<Double>](repeating: .zero, count: 9)
        var gridCounts = [Int](repeating: 0, count: 9)
        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * bytesPerPixel
                let a = Double(rawData[offset + 3]) / 255.0
                guard a > 0.1 else { continue }
                let index = min(2, y * 3 / size) * 3 + min(2, x * 3 / size)
                grid[index] += SIMD3(
                    Double(rawData[offset]) / 255.0,
                    Double(rawData[offset + 1]) / 255.0,
                    Double(rawData[offset + 2]) / 255.0)
                gridCounts[index] += 1
            }
        }
        for index in grid.indices where gridCounts[index] > 0 {
            grid[index] *= 1 / Double(gridCounts[index])
        }

        var samples: [(h: CGFloat, s: CGFloat, b: CGFloat, weight: CGFloat)] = []
        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * bytesPerPixel
                let r = CGFloat(rawData[offset]) / 255.0
                let g = CGFloat(rawData[offset + 1]) / 255.0
                let b_val = CGFloat(rawData[offset + 2]) / 255.0
                let a = CGFloat(rawData[offset + 3]) / 255.0
                guard a > 0.1 else { continue }

                // Convert RGB to HSB
                let maxC = max(r, max(g, b_val))
                let minC = min(r, min(g, b_val))
                let delta = maxC - minC

                var h: CGFloat = 0
                let s: CGFloat = maxC == 0 ? 0 : delta / maxC
                let b: CGFloat = maxC

                if delta > 0.00001 {
                    if r == maxC {
                        h = (g - b_val) / delta
                    } else if g == maxC {
                        h = 2 + (b_val - r) / delta
                    } else {
                        h = 4 + (r - g) / delta
                    }
                    h /= 6.0
                    if h < 0 { h += 1.0 }
                }

                // Weight vivid mid-brightness pixels highest.
                let weight = s * (1 - abs(b - 0.55))
                samples.append((h, s, b, max(weight, 0.01)))
            }
        }
        guard !samples.isEmpty else { return .fallback }

        // Dominant hue = weighted circular mean.
        var sinSum: CGFloat = 0, cosSum: CGFloat = 0, weightSum: CGFloat = 0
        var satSum: CGFloat = 0, brightSum: CGFloat = 0
        for sample in samples {
            let angle = sample.h * 2 * .pi
            sinSum += sin(angle) * sample.weight
            cosSum += cos(angle) * sample.weight
            satSum += sample.s * sample.weight
            brightSum += sample.b * sample.weight
            weightSum += sample.weight
        }
        var hue = atan2(sinSum, cosSum) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let saturation = min(satSum / weightSum * 1.15, 0.72)
        let brightness = brightSum / weightSum

        let primary = Color(hue: hue, saturation: saturation,
                            brightness: min(max(brightness, 0.32), 0.5))
        let secondary = Color(hue: (hue + 0.06).truncatingRemainder(dividingBy: 1),
                              saturation: min(saturation * 1.1, 0.8),
                              brightness: min(max(brightness * 0.5, 0.12), 0.26))
        return ArtworkColors(
            primary: primary,
            secondary: secondary,
            flowing: FlowPalette.displayColors(grid),
            luminous: FlowPalette.luminousColor(grid))
    }
}

/// MeloX `ArtworkFlowingLightPalette` 的移植：把封面分区色压到一组
/// 低明度、高饱和的目标值，背景就不会被浅色封面冲成一片灰白。
private enum FlowPalette {
    private struct HSV {
        var h: Double
        var s: Double
        var v: Double
    }

    private static let targetValues: [Double] = [
        0.34, 0.46, 0.28,
        0.27, 0.50, 0.36,
        0.17, 0.30, 0.15,
    ]
    private static let targetSaturations: [Double] = [
        0.76, 0.64, 0.82,
        0.84, 0.66, 0.78,
        0.90, 0.80, 0.92,
    ]

    static func displayColors(_ grid: [SIMD3<Double>]) -> [SIMD3<Double>] {
        guard grid.count == targetValues.count else { return grid }
        let source = grid.map(hsv)
        guard !source.isEmpty else { return grid }
        let anchor = source.max { vividness($0) < vividness($1) }
            ?? HSV(h: 0.62, s: 0.72, v: 0.48)
        let average = source.map(\.v).reduce(0, +) / Double(source.count)
        let strength = min(max(anchor.s / 0.34, 0), 1)

        return source.indices.map { index in
            let color = source[index]
            let usesSourceHue = color.s >= 0.16 && color.v >= 0.08
            let hue = usesSourceHue
                ? blendedHue(anchor.h, color.h, destinationWeight: 0.62)
                : anchor.h
            let artworkSaturation = color.s * 0.58 + anchor.s * 0.42
            let roleSaturation = 0.16 + (targetSaturations[index] - 0.16) * strength
            let saturation = min(max(max(roleSaturation, artworkSaturation), 0.12), 0.96)
            let valueOffset = min(max(color.v - average, -0.12), 0.12) * 0.24
            let value = min(max(targetValues[index] + valueOffset, 0.12), 0.54)
            return rgb(HSV(h: hue, s: saturation, v: value))
        }
    }

    static func luminousColor(_ grid: [SIMD3<Double>]) -> SIMD3<Double> {
        let anchor = grid.map(hsv).max { vividness($0) < vividness($1) }
            ?? HSV(h: 0.62, s: 0.72, v: 0.48)
        let saturation = anchor.s >= 0.12 ? max(anchor.s, 0.68) : 0.12
        return rgb(HSV(h: anchor.h, s: saturation, v: 0.90))
    }

    private static func vividness(_ color: HSV) -> Double {
        color.s * (0.38 + color.v * 0.62)
    }

    private static func blendedHue(_ source: Double, _ destination: Double,
                                   destinationWeight: Double) -> Double {
        var delta = destination - source
        if delta > 0.5 { delta -= 1 }
        if delta < -0.5 { delta += 1 }
        let value = source + delta * destinationWeight
        return value < 0 ? value + 1 : (value >= 1 ? value - 1 : value)
    }

    private static func hsv(_ rgb: SIMD3<Double>) -> HSV {
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else {
            return HSV(h: 0, s: 0, v: 0)
        }
        let maximum = max(rgb.x, max(rgb.y, rgb.z))
        let minimum = min(rgb.x, min(rgb.y, rgb.z))
        let delta = maximum - minimum
        var hue = 0.0
        if delta > 0.00001 {
            if rgb.x == maximum {
                hue = (rgb.y - rgb.z) / delta
            } else if rgb.y == maximum {
                hue = 2 + (rgb.z - rgb.x) / delta
            } else {
                hue = 4 + (rgb.x - rgb.y) / delta
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return HSV(h: hue, s: maximum == 0 ? 0 : delta / maximum, v: maximum)
    }

    private static func rgb(_ color: HSV) -> SIMD3<Double> {
        guard color.h.isFinite, color.s.isFinite, color.v.isFinite else { return .zero }
        let sector = min(max(color.h * 6, 0), 5.999999)
        let index = Int(floor(sector))
        let fraction = sector - floor(sector)
        let p = color.v * (1 - color.s)
        let q = color.v * (1 - color.s * fraction)
        let t = color.v * (1 - color.s * (1 - fraction))
        switch index {
        case 0: return SIMD3(color.v, t, p)
        case 1: return SIMD3(q, color.v, p)
        case 2: return SIMD3(p, color.v, t)
        case 3: return SIMD3(p, q, color.v)
        case 4: return SIMD3(t, p, color.v)
        default: return SIMD3(color.v, p, q)
        }
    }
}

extension ArtworkColors {
    /// 两种颜色转成 `CGColor`，给 Core Graphics 绘制用（评论分享卡片）。
    var cgColors: (CGColor, CGColor) {
        #if os(iOS)
        return (UIColor(primary).cgColor, UIColor(secondary).cgColor)
        #else
        return (NSColor(primary).cgColor, NSColor(secondary).cgColor)
        #endif
    }
}
