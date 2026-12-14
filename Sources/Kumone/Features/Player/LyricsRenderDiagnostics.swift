#if os(iOS)
import SwiftUI
import UIKit

/// 歌词渲染诊断（专用于「切歌后整首没有歌词，退出播放页再进才有」）。
///
/// 时钟诊断证明过：词在、时钟在走，但屏幕上没有内容——也就是渲染器
/// 停止出帧。出帧取决于四个闸门，从外面看不出来：
///
/// - 视图还在不在窗口里（层级被摘掉 / 被别的 representable 抢走）
/// - 祖先有没有 alpha=0 或 isHidden（被当成不可见）
/// - `automaticDisplayUpdates` 有没有被关掉（歌词页被当成不在前台）
/// - display link 到底跑没跑
///
/// 这里把每个歌词面板（`MelismaLyricsModel` 一份）的这四项、文档组数、
/// 最后一帧的时间与年龄、最近一次装载的结果全部记下来，并能一键复制。
/// 复制出来的报告里，`verdict` 一行直接给结论。
@MainActor
final class LyricsRenderDiagnostics: ObservableObject {
    static let shared = LyricsRenderDiagnostics()

    struct Surface: Identifiable {
        var source: Int
        var compact: Bool
        /// 渲染器文档的分组数；0 = 没有文档。
        var groups: Int
        /// 最后一帧的时间轴上时间（秒）。
        var frameTime: TimeInterval
        /// 距离最后一帧更新过去了多久（秒）。一直长大 = 停帧。
        var frameAge: TimeInterval
        /// 喂给渲染器的文档时间。
        var fed: TimeInterval
        /// 渲染器内部时钟。
        var renderer: TimeInterval
        var following: Bool
        var installedLyrics: Bool
        var installedTTML: Bool
        var installedTrackKey: String
        var lastAction: String
        var lastActionAge: TimeInterval
        var windowAttached: Bool
        var bounds: CGSize
        var alpha: CGFloat
        var hiddenAncestor: Bool
        /// 第一个被判为不可见的祖先：类名 + alpha + isHidden + 层数。
        var hiddenAncestorDetail: String
        var autoUpdates: Bool
        var linkRunning: Bool
        var updatedAt: Date

        var id: Int { source }

        /// 这个面板看起来「该画却没画」。
        var stalled: Bool {
            groups > 0 && frameAge > 2
        }
    }

    @Published private(set) var surfaces: [Surface] = []

    private var stored: [Int: Surface] = [:]

    func note(_ surface: Surface) {
        stored[surface.source] = surface
        // 0.25 秒一拍的展示节奏够了；每次都派发会让 HUD 自己成为负担。
        let sorted = stored.values.sorted {
            if $0.compact != $1.compact { return !$0.compact }
            let a = $0.bounds.width * $0.bounds.height
            let b = $1.bounds.width * $1.bounds.height
            if a != b { return a > b }
            return $0.source < $1.source
        }
        surfaces = sorted
    }

    /// 正在看的那一块：优先非 compact、面积最大、最近有更新。
    var primary: Surface? { surfaces.first }

    func report() -> String {
        let player = PlayerService.shared
        let f = LyricsRenderDiagnostics.fmt
        var rows: [String] = []
        rows.append("Kumone 歌词渲染诊断 \(Self.stamp(Date()))")
        if let track = player.currentTrack {
            rows.append("track=\(track.id) \(track.name) — \(track.artistNames)")
        } else {
            rows.append("track=nil")
        }
        let lineCount = player.lyrics?.lines.count ?? 0
        rows.append("quality=\(player.servedQuality ?? "-") lyrics=\(lineCount)行 ttml=\(player.lyricTTML?.document.groups.count ?? 0)组")
        rows.append("live=\(f(player.livePlaybackTime)) progress=\(f(player.progress)) duration=\(f(player.duration)) playing=\(player.isPlaying) buffering=\(player.isBuffering) phase=\(player.lyricsPhase)")
        rows.append("lyricsTrack=\(player.lyricsTrackID.map(String.init) ?? "nil") currentTrack=\(player.currentTrack.map { String($0.id) } ?? "nil")")
        if let raw = player.autoMixDebugSnapshot {
            rows.append("engine=\(raw.isFile ? "file" : "stream") deck=\(raw.deck) raw=\(f(raw.raw)) lead=\(f(raw.lead))")
        }
        rows.append("--- surfaces (\(surfaces.count)) ---")
        for surface in surfaces {
            rows.append("src=\(String(format: "%04x", surface.source)) compact=\(surface.compact ? 1 : 0) doc=\(surface.groups) frame=\(surface.frameTime < 0 ? "—" : f(surface.frameTime)) frameAge=\(surface.frameAge < 0 ? "—" : f(surface.frameAge) + "s") stall=\(surface.stalled ? 1 : 0)")
            rows.append("  clock fed=\(f(surface.fed)) renderer=\(f(surface.renderer)) following=\(surface.following ? 1 : 0)")
            rows.append("  model installed(lyrics=\(surface.installedLyrics ? 1 : 0) ttml=\(surface.installedTTML ? 1 : 0) key=\(surface.installedTrackKey.isEmpty ? "-" : surface.installedTrackKey)) last=\(surface.lastAction) \(f(surface.lastActionAge))s ago")
            rows.append("  view win=\(surface.windowAttached ? 1 : 0) bounds=\(Int(surface.bounds.width))x\(Int(surface.bounds.height)) alpha=\(f(Double(surface.alpha))) hiddenAncestor=\(surface.hiddenAncestor ? 1 : 0) auto=\(surface.autoUpdates ? 1 : 0) link=\(surface.linkRunning ? 1 : 0)")
            if surface.hiddenAncestor, !surface.hiddenAncestorDetail.isEmpty {
                rows.append("  hidden by \(surface.hiddenAncestorDetail)")
            }
            rows.append("  sample=\(f(Date().timeIntervalSince(surface.updatedAt)))s ago")
        }
        rows.append("verdict: \(verdict())")
        return rows.joined(separator: "\n")
    }

    /// 一句话结论：按「从前到后」的顺序找第一个关掉的闸门。
    /// 封面下的小窗（compact）单独存在时不算异常，只有全屏面板才是主角。
    func verdict() -> String {
        let full = surfaces.filter { !$0.compact }
        let candidates = full.isEmpty ? surfaces : full
        guard !candidates.isEmpty else { return "没有任何歌词面板在跑" }
        if candidates.count > 1 {
            return "同时有 \(candidates.count) 个全屏歌词面板，报告混在一起——先看 src 是否交替"
        }
        guard let s = candidates.first, s.groups > 0 else {
            return "渲染器里没有文档（装载没走到或已被清空）"
        }
        // 采样本身停了 = 这个面板的 0.2 秒心跳没在跑（model 没绑上，
        // 或者 bind 被摘掉），那它既不会装词也不会出帧。
        if Date().timeIntervalSince(s.updatedAt) > 1.5 {
            return "✅面板心跳停了：0.2 秒的 push 没在跑（model 没绑上）"
        }
        if !s.windowAttached { return "✅文档在，但歌词视图不在窗口里（层级被摘掉了）" }
        if s.hiddenAncestor { return "✅文档在，但有祖先 alpha≈0 / isHidden，渲染被当成不可见" }
        if !s.autoUpdates { return "✅文档在，automaticDisplayUpdates=false（歌词页被当成不在前台）" }
        if !s.linkRunning { return "✅文档在、视图可见，但 display link 没跑（出帧停了）" }
        if s.stalled { return "✅文档在、link 在跑，但最后一帧停在 \(LyricsRenderDiagnostics.fmt(s.frameAge)) 秒前" }
        if s.groups > 0, s.frameAge < 2 { return "正常：文档在，帧在更新" }
        return "正常"
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func fmt(_ value: TimeInterval) -> String {
        guard value.isFinite else { return "nan" }
        return String(format: "%.2f", value)
    }
}

/// 悬浮小面板（独立 UIWindow，盖在 fullScreenCover 上）。
struct LyricsRenderHUD: View {
    @ObservedObject private var diagnostics = LyricsRenderDiagnostics.shared
    @ObservedObject private var player = PlayerService.shared

    let onMove: (CGSize) -> Void
    let onClose: () -> Void

    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("LYRICS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                    Text("\(diagnostics.surfaces.count) surface")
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
                if let surface = diagnostics.primary {
                    Text("doc \(surface.groups)  frame \(surface.frameTime < 0 ? "—" : fmt(surface.frameTime))  age \(surface.frameAge < 0 ? "—" : fmt(surface.frameAge) + "s")")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(surface.stalled ? .orange : .white)
                    Text("win \(surface.windowAttached ? 1 : 0)  auto \(surface.autoUpdates ? 1 : 0)  link \(surface.linkRunning ? 1 : 0)  \(Int(surface.bounds.width))x\(Int(surface.bounds.height))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    Text("no lyric surface")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.orange)
                }
                Text(diagnostics.verdict())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(verdictColor)
                    .lineLimit(2)
                Text("\(player.lyrics?.lines.count ?? 0) lines · live \(fmt(player.livePlaybackTime)) · \(player.lyricsPhase)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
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

    private var verdictColor: Color {
        diagnostics.verdict().hasPrefix("正常") ? .green : .orange
    }

    private func fmt(_ value: TimeInterval) -> String {
        LyricsRenderDiagnostics.fmt(value)
    }

    private func copy() {
        UIPasteboard.general.string = diagnostics.report()
    }
}

/// 独立悬浮窗：盖在 fullScreenCover / sheet 之上，只占面板自身大小。
@MainActor
final class LyricsRenderHUDController {
    static let shared = LyricsRenderHUDController()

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
        let size = CGSize(width: 380, height: 150)
        let bounds = scene.keyWindow?.bounds ?? scene.screen.bounds
        let origin = CGPoint(x: bounds.midX - size.width / 2,
                             y: bounds.minY + 120)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: origin, size: size)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        let root = LyricsRenderHUD(
            onMove: { [weak self] delta in self?.move(by: delta) },
            onClose: {
                SettingsManager.shared.showsLyricsRenderDiagnostics = false
                LyricsRenderHUDController.shared.setVisible(false)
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
