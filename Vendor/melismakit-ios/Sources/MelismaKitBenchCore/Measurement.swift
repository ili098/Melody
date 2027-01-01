#if os(macOS)
import AppKit
import Foundation
import MelismaKit

///
/// `MelismaKitProbe` ****nearest-rank
/// 120fps Bench Probe
public enum Measure {

    public struct FrameStats: Codable, Sendable {
        public var count: Int
        public var p50: Double
        public var p95: Double
        public var p99: Double
        public var max: Double
        public var over8ms: Int
        public var over16ms: Int

        public init(values: [Double]) {
            let sorted = values.sorted()
            count = sorted.count
            max = sorted.last ?? 0
            func percentile(_ q: Double) -> Double {
                guard !sorted.isEmpty else { return 0 }
                return sorted[Int(Double(sorted.count - 1) * q)]
            }
            p50 = percentile(0.50)
            p95 = percentile(0.95)
            p99 = percentile(0.99)
            over8ms = sorted.filter { $0 > 8.33 }.count
            over16ms = sorted.filter { $0 > 16.67 }.count
        }
    }

    public struct LoadTiming: Codable, Sendable {
        public var decodeMS: Double
        public var installMS: Double
        public var firstRenderMS: Double
        public var totalMS: Double
    }

    @MainActor
    public static func loadTiming(ttml: Data, width: Double, height: Double) throws -> LoadTiming {
        _ = NSApplication.shared
        let decodeStart = CACurrentMediaTime()
        let document = try TTMLDecoder().decode(ttml)
        let installStart = CACurrentMediaTime()
        let view = LyricsView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.automaticDisplayUpdates = false
        view.install(document: document, time: 0, playing: false, hostTime: 0)
        let renderStart = CACurrentMediaTime()
        view.render(at: 0)
        let end = CACurrentMediaTime()
        return LoadTiming(
            decodeMS: (installStart - decodeStart) * 1000,
            installMS: (renderStart - installStart) * 1000,
            firstRenderMS: (end - renderStart) * 1000,
            totalMS: (renderStart - decodeStart) * 1000
        )
    }

    @MainActor
    public static func frameTiming(
        ttml: Data,
        seconds: Double,
        fps: Double = 120,
        width: Double,
        height: Double
    ) throws -> (view: LyricsView, frames: [LyricsFrame], stats: FrameStats) {
        _ = NSApplication.shared
        let view = LyricsView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.automaticDisplayUpdates = false
        try view.load(ttml: ttml, time: 0, playing: true, hostTime: 0)
        let total = Int(max(0, seconds) * fps)
        var frames: [LyricsFrame] = []
        frames.reserveCapacity(total + 1)
        for tick in 0...total {
            frames.append(view.render(at: Double(tick) / fps))
        }
        let stats = FrameStats(values: frames.dropFirst().map(\.renderMilliseconds))
        return (view, frames, stats)
    }
}

#endif
