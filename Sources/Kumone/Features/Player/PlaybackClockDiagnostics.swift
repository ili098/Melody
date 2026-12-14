#if os(iOS)
import SwiftUI
import UIKit

/// 播放时钟诊断：把「引擎位置 / 发布进度 / 歌词渲染时间」摆在一起。
///
/// 歌词和人声对不上时，用户打开悬浮窗、在出问题的那一句上点「复制报告」，
/// 报告里就带有三层时钟的实际数字和当前聚焦行——偏差发生在引擎、发布
/// 进度还是歌词层，一眼能分出来，不用再靠猜。
@MainActor
final class PlaybackClockDiagnostics: ObservableObject {
    static let shared = PlaybackClockDiagnostics()

    struct LyricsSample {
        /// 喂给渲染器的时间（文档时间轴）。
        var fed: TimeInterval = 0
        /// 渲染器自己走到的位置。
        var renderer: TimeInterval = 0
        /// TTML 整体平移量。
        var shift: TimeInterval = 0
        /// 当前焦点行下标（-1 = 未装载）。
        var focus: Int = -1
        var playing: [Int] = []
        var highlighted: [Int] = []
        var groups: Int = 0
        var following = true
        var at = Date()
    }

    @Published private(set) var lyrics = LyricsSample()

    struct LogEntry {
        var at: Date
        var live: TimeInterval
        var raw: TimeInterval?
        var renderer: TimeInterval
        var fed: TimeInterval
        var focus: Int
        var expected: Int
        var groups: Int
    }

    /// 最近约两分钟的时钟采样（5Hz）。用户往往在跑偏之后才点复制，
    /// 所以按秒下采样 + 保留所有异常点，看趋势就能定位是哪一层在漂。
    private var history: [LogEntry] = []
    private var lastLogAt = Date.distantPast

    func note(fed: TimeInterval, renderer: TimeInterval, shift: TimeInterval,
              focus: Int, playing: Set<Int>, highlighted: Set<Int>,
              groups: Int, following: Bool) {
        let now = Date()
        lyrics = LyricsSample(
            fed: fed, renderer: renderer, shift: shift, focus: focus,
            playing: playing.sorted(), highlighted: highlighted.sorted(),
            groups: groups, following: following, at: now)
        guard now.timeIntervalSince(lastLogAt) >= 0.2 else { return }
        lastLogAt = now
        let player = PlayerService.shared
        let lines = player.lyrics?.lines ?? []
        var expected = -1
        for (index, line) in lines.enumerated() {
            if line.time <= fed + 0.001 { expected = index } else { break }
        }
        history.append(LogEntry(
            at: now, live: player.livePlaybackTime,
            raw: player.autoMixDebugSnapshot?.raw,
            renderer: renderer, fed: fed,
            focus: focus, expected: expected, groups: groups))
        if history.count > 600 { history.removeFirst(history.count - 600) }
    }

    /// 生成可粘贴的报告。所有字段都带真实数字，不省略。
    func report() -> String {
        let player = PlayerService.shared
        let sample = lyrics
        let raw = player.autoMixDebugSnapshot
        let live = player.livePlaybackTime
        let track = player.currentTrack
        let duration = player.duration
        let lines = player.lyrics?.lines ?? []
        let f = Self.fmt

        func lineText(_ index: Int) -> String {
            guard lines.indices.contains(index) else { return "—" }
            let line = lines[index]
            return "\(index) \"\(line.text)\" \(f(line.time))–\(f(line.end))"
        }
        func expectedIndex(at time: TimeInterval) -> Int {
            var result = -1
            for (index, line) in lines.enumerated() {
                if line.time <= time + 0.001 { result = index } else { break }
            }
            return result
        }

        var rows: [String] = []
        rows.append("Kumone 时钟诊断 \(Self.stamp(Date()))")
        rows.append("track=\(track.map { "\($0.id) \($0.name) — \($0.artistNames)" } ?? "nil")")
        rows.append("quality=\(player.servedQuality ?? "-") duet=\(lines.isEmpty ? "-" : "\(lines.count)行")")
        if let raw {
            rows.append("automix=on engine=\(raw.isFile ? "file" : "stream") deck=\(raw.deck) raw=\(f(raw.raw)) lead=\(f(raw.lead))")
        } else {
            rows.append("automix=off")
        }
        rows.append("live=\(f(live)) progress=\(f(player.progress)) duration=\(f(duration))")
        rows.append("playing=\(player.isPlaying) buffering=\(player.isBuffering) phase=\(player.lyricsPhase) lyricsTrack=\(player.lyricsTrackID.map(String.init) ?? "nil")")
        rows.append("lyrics fed=\(f(sample.fed)) renderer=\(f(sample.renderer)) shift=\(f(sample.shift)) following=\(sample.following)")
        rows.append("lyrics focus=\(sample.focus)/\(sample.groups) playing=\(sample.playing) highlighted=\(sample.highlighted)")
        rows.append("displayedLine: \(lineText(sample.focus))")
        rows.append("expectedLine@live: \(lineText(expectedIndex(at: live + sample.shift)))")
        rows.append("delta(renderer-live)=\(f(sample.renderer - live - sample.shift))")
        // 历史采样：按秒下采样，保留所有「Δ 超过 0.4 秒」或「高亮行和应该
        // 高亮的行不一致」的异常点。跑偏之后再点复制也能从趋势里看出来。
        rows.append("--- history (\(history.count) samples) ---")
        var kept = 0
        var lastKeptAt = Date.distantPast
        var maxDelta: TimeInterval = 0
        var mismatches = 0
        for entry in history {
            let delta = entry.renderer - entry.live
            maxDelta = max(maxDelta, abs(delta))
            let mismatch = entry.expected >= 0 && entry.focus != entry.expected
            if mismatch { mismatches += 1 }
            let outlier = abs(delta) > 0.4 || mismatch
            guard outlier || entry.at.timeIntervalSince(lastKeptAt) >= 1 else { continue }
            lastKeptAt = entry.at
            kept += 1
            guard kept <= 240 else { continue }
            rows.append("\(Self.clock(entry.at)) live=\(f(entry.live)) raw=\(entry.raw.map(f) ?? "-") rend=\(f(entry.renderer)) d=\(f(delta)) f=\(entry.focus) exp=\(entry.expected) n=\(entry.groups)")
        }
        rows.append("summary max|d|=\(f(maxDelta)) mismatched=\(mismatches)/\(history.count)")
        return rows.joined(separator: "\n")
    }

    static func fmt(_ value: TimeInterval) -> String {
        guard value.isFinite else { return "nan" }
        return String(format: "%.3f", value)
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.S"
        return formatter.string(from: date)
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

/// 悬浮在系统播放页之上的小面板（独立 UIWindow，盖在 fullScreenCover 上）。
struct PlaybackClockHUD: View {
    @ObservedObject private var player = PlayerService.shared
    @ObservedObject private var diagnostics = PlaybackClockDiagnostics.shared

    let onMove: (CGSize) -> Void
    let onClose: () -> Void

    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("CLOCK")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                    Text(modeText)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer(minLength: 0)
                    Button(action: copy) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.8))
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.6))
                }
                Text(clockText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
                Text("Δ \(fmt(rendererDelta))  lead \(fmt(leadText))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(deltaColor)
                Text(lineText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                Text("expected \(expectedDescription)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.orange.opacity(0.9))
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(.white.opacity(0.14)))
        }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    let delta = CGSize(
                        width: value.translation.width - lastTranslation.width,
                        height: value.translation.height - lastTranslation.height)
                    lastTranslation = value.translation
                    onMove(delta)
                }
                .onEnded { _ in lastTranslation = .zero }
        )
    }

    private var raw: (raw: TimeInterval, lead: TimeInterval, isFile: Bool, deck: String)? {
        player.autoMixDebugSnapshot
    }

    private var leadText: TimeInterval { raw?.lead ?? 0 }

    private var rendererDelta: TimeInterval {
        diagnostics.lyrics.renderer - player.livePlaybackTime - diagnostics.lyrics.shift
    }

    private var modeText: String {
        guard let raw else { return "AVPlayer" }
        return "\(raw.isFile ? "FILE" : "STREAM") \(raw.deck.uppercased())"
    }

    private var clockText: String {
        let sample = diagnostics.lyrics
        return "raw \(fmt(raw?.raw ?? player.progress))  live \(fmt(player.livePlaybackTime))  prog \(fmt(player.progress))"
    }

    private var lineText: String {
        let sample = diagnostics.lyrics
        let lines = player.lyrics?.lines ?? []
        guard lines.indices.contains(sample.focus) else {
            return "line — / \(sample.groups)"
        }
        let line = lines[sample.focus]
        return "line \(sample.focus)/\(sample.groups) \(fmt(line.time))–\(fmt(line.end)) \"\(line.text)\""
    }

    private var expectedDescription: String {
        let live = player.livePlaybackTime + diagnostics.lyrics.shift
        let lines = player.lyrics?.lines ?? []
        var index = -1
        for (i, line) in lines.enumerated() {
            if line.time <= live + 0.001 { index = i } else { break }
        }
        guard lines.indices.contains(index) else { return "—" }
        let line = lines[index]
        return "line \(index) \(fmt(line.time)) \"\(line.text)\""
    }

    private var deltaColor: Color {
        abs(rendererDelta) > 0.5 ? .red : (abs(rendererDelta) > 0.2 ? .orange : .green)
    }

    private func fmt(_ value: TimeInterval) -> String {
        PlaybackClockDiagnostics.fmt(value)
    }

    private func copy() {
        UIPasteboard.general.string = diagnostics.report()
    }
}

/// 独立悬浮窗：盖在 fullScreenCover / sheet 之上，只占面板自身大小。
@MainActor
final class PlaybackClockHUDController {
    static let shared = PlaybackClockHUDController()

    private var window: UIWindow?
    private var hosting: UIHostingController<AnyView>?

    func setVisible(_ visible: Bool) {
        if visible { show() } else { hide() }
    }

    private func show() {
        guard window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let size = CGSize(width: 360, height: 152)
        let bounds = scene.keyWindow?.bounds ?? scene.screen.bounds
        let origin = CGPoint(x: bounds.midX - size.width / 2,
                             y: bounds.maxY - size.height - 150)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: origin, size: size)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        let root = PlaybackClockHUD(
            onMove: { [weak self] delta in self?.move(by: delta) },
            onClose: {
                SettingsManager.shared.showsClockDiagnostics = false
                PlaybackClockHUDController.shared.setVisible(false)
            })
        let host = UIHostingController(rootView: AnyView(root))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        self.hosting = host
    }

    private func move(by delta: CGSize) {
        guard let window else { return }
        window.frame.origin.x += delta.width
        window.frame.origin.y += delta.height
    }

    private func hide() {
        window?.isHidden = true
        window = nil
        hosting = nil
    }
}
#endif
