import SwiftUI

/// 「播放信息」：这首歌实际走的哪条链路、拿到了什么音质与多大的文件，
/// 以及换源 / 降质的全过程。
///
/// 入口在播放页的「更多」菜单里；LX 音源页顶部也会给出最近一次的摘要。
struct PlaybackInfoView: View {
    @ObservedObject private var diagnostics = PlaybackDiagnostics.shared
    @ObservedObject private var lxStore = LxScriptStore.shared
    @ObservedObject private var player = PlayerService.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let report = diagnostics.report,
                   report.trackID == player.currentTrack?.id {
                    content(report)
                } else if diagnostics.report != nil, player.currentTrack != nil {
                    // 报告还停在上一首：这条路径以前会照旧渲染，于是出现
                    // 「正在放这首，播放信息却是上一首的音源和音质」。
                    resolvingState
                } else {
                    emptyState
                }
            }
            .navigationTitle("播放信息")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            #if os(macOS)
            .frame(minWidth: 460, idealWidth: 520, minHeight: 540, idealHeight: 660)
            #endif
        }
    }

    // MARK: - 内容

    private func content(_ report: PlaybackDiagnostics.Report) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                trackHeader(report)
                sourceCard(report)
                if let failure = report.failure {
                    failureCard(failure)
                }
                if report.hadRetries || report.degraded || report.isTrial || report.fallbackReason != nil {
                    noticeCards(report)
                }
                metricsCard(report)
                if !report.attempts.isEmpty {
                    attemptsCard(report)
                }
            }
            .padding(16)
        }
        .background(Color.gray.opacity(0.08))
    }

    private func trackHeader(_ report: PlaybackDiagnostics.Report) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: report.artwork?.resizedImageURL(160), animated: false)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(report.servedQuality == nil
                     ? report.title
                     : "\(report.title) · \(qualityName(report.servedQuality))")
                    .font(.headline)
                    .lineLimit(2)
                Text(report.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !report.album.isEmpty {
                    Text(report.album)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func sourceCard(_ report: PlaybackDiagnostics.Report) -> some View {
        let noSource = report.route == .official && lxStore.enabledScripts.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: routeIcon(report))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(noSource ? "官方音源（未导入 LX 音源）" : sourceTitle(report))
                        .font(.subheadline.weight(.semibold))
                    if sourceSubtitle(report, noSource: noSource).isEmpty == false {
                        Text(sourceSubtitle(report, noSource: noSource))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if report.route == .cloud {
                    Pill(text: "云盘", color: .orange)
                }
            }
            if noSource {
                Divider()
                Label("导入 LX 音源后，非云盘歌曲会优先走脚本", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func failureCard(_ reason: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 3) {
                Text("播放失败")
                    .font(.subheadline.weight(.semibold))
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func noticeCards(_ report: PlaybackDiagnostics.Report) -> some View {
        VStack(spacing: 8) {
            if report.switchedSource {
                noticeRow(
                    icon: "arrow.triangle.swap",
                    title: "已自动换源",
                    detail: "前一个脚本取不到地址，已换到「\(report.scriptName ?? "下一个音源")」",
                    color: .orange
                )
            }
            if report.degraded {
                noticeRow(
                    icon: "arrow.down.right.circle",
                    title: "已自动降低音质",
                    detail: "设置偏好 \(qualityName(report.requestedQuality))，实际 \(qualityName(report.servedQuality))",
                    color: .blue
                )
            }
            if let reason = report.fallbackReason {
                noticeRow(
                    icon: "arrow.uturn.backward.circle",
                    title: "已回退官方音源",
                    detail: "LX 脚本都没给出地址：\(reason)",
                    color: .orange
                )
            }
            if report.isTrial {
                noticeRow(
                    icon: "hourglass",
                    title: "试听片段",
                    detail: "版权方只给了试听，完整版需要会员",
                    color: .yellow
                )
            }
        }
    }

    private func noticeRow(icon: String, title: String, detail: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func metricsCard(_ report: PlaybackDiagnostics.Report) -> some View {
        VStack(spacing: 0) {
            metricRow("实际音质", qualityName(report.servedQuality), systemImage: "waveform")
            Divider().padding(.leading, 34)
            metricRow("设置偏好", qualityName(report.requestedQuality), systemImage: "slider.horizontal.3")
            Divider().padding(.leading, 34)
            metricRow("文件大小", report.sizeText ?? (report.probed ? "未知" : "探测中…"),
                      systemImage: "internaldrive")
            Divider().padding(.leading, 34)
            metricRow("码率", report.bitrateText ?? "未知", systemImage: "speedometer")
            Divider().padding(.leading, 34)
            metricRow("格式", report.format ?? "未知", systemImage: "doc")
            if let host = report.host, !host.isEmpty {
                Divider().padding(.leading, 34)
                metricRow("来源主机", host, systemImage: "network")
            }
            if let origin = player.lyricOrigin {
                Divider().padding(.leading, 34)
                metricRow("歌词来源", origin.displayText, systemImage: "text.quote")
            }
            if report.host != nil {
                Divider().padding(.leading, 34)
                Button {
                    diagnostics.reprobe()
                } label: {
                    Label("重新探测", systemImage: "arrow.clockwise")
                        .font(.subheadline)
                }
                .padding(.top, 6)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func metricRow(_ title: String, _ value: String, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 8)
    }

    private func attemptsCard(_ report: PlaybackDiagnostics.Report) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("解析记录")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(report.attempts.count) 次")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(report.attempts.suffix(12).enumerated()), id: \.element.id) { _, attempt in
                HStack(spacing: 8) {
                    Image(systemName: attempt.error == nil ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(attempt.error == nil ? .green : .red)
                    Text(attempt.script ?? String(localized: "官方"))
                        .font(.caption)
                        .lineLimit(1)
                    Text(qualityName(attempt.quality))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    if let error = attempt.error {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(.red.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            if report.attempts.count > 12 {
                Text("只显示最近 12 次")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 报告还没轮到当前这首歌（或刚 begin、还没拿到地址）。
    private var resolvingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("正在解析播放地址…")
                .font(.subheadline.weight(.medium))
            Text("拿到地址后这里会显示实际音质、码率和来源脚本")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("还没有播放记录")
                .font(.headline)
            Text("播放一首歌后，这里会显示实际音源、音质和文件大小。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.gray.opacity(0.08))
    }

    // MARK: - 文案

    private func routeIcon(_ report: PlaybackDiagnostics.Report) -> String {
        if report.phase == .resolving { return "hourglass" }
        switch report.route {
        case .official: return "music.note.house"
        case .cloud: return "cloud"
        case .lx: return "bolt.horizontal.circle"
        case .cache: return "internaldrive"
        case .download: return "arrow.down.circle"
        }
    }

    private func sourceTitle(_ report: PlaybackDiagnostics.Report) -> String {
        if report.phase == .resolving { return "正在解析播放地址" }
        // 失败时不要写「官方音源」：iOS 上非云盘歌根本不会去请求官方接口，
        // route 停在 .official 只是默认值。只要导入过脚本，就按 LX 失败来写。
        if report.route == .official, report.failure != nil,
           !LxScriptStore.shared.enabledScripts.isEmpty {
            return "LX 音源 · 未取到地址"
        }
        switch report.route {
        case .official:
            return report.fallbackReason == nil ? "官方音源" : "官方音源 · 兜底"
        case .cloud: return "云盘 · 官方地址"
        case .lx: return report.scriptName ?? "未知脚本"
        case .cache: return "缓存播放"
        case .download: return "已下载到本机"
        }
    }

    private func sourceSubtitle(_ report: PlaybackDiagnostics.Report, noSource: Bool) -> String {
        if report.phase == .resolving {
            return LxScriptStore.shared.enabledScripts.isEmpty
                ? "正在请求网易云官方接口"
                : "已向导入的 \(LxScriptStore.shared.enabledScripts.count) 个音源发出请求"
        }
        if noSource { return "官方接口直接返回播放地址" }
        if report.route == .official, report.failure != nil,
           !LxScriptStore.shared.enabledScripts.isEmpty {
            return "已询问导入的脚本，没有一个返回可播放的地址"
        }
        switch report.route {
        case .official:
            return report.fallbackReason == nil
                ? "网易云官方接口直接返回播放地址"
                : "非云盘歌曲本应走 LX，脚本全失败后才回退到这里"
        case .cloud: return "用户上传的云盘文件，不受版权限制"
        case .lx: return ""
        case .cache: return "上次播放留下的缓存，没有重新请求音源"
        case .download: return "使用已下载的文件，优先于任何网络音源"
        }
    }

    private func qualityName(_ quality: String?) -> String {
        switch quality?.lowercased() {
        case nil, "": return "未知"
        case "standard", "128k": return "标准 · 128 kbps"
        case "higher", "192k": return "较高 · 192 kbps"
        case "exhigh", "320k": return "极高 · 320 kbps"
        case "lossless", "flac": return "无损 · FLAC"
        case "hires", "flac24bit": return "Hi-Res · FLAC 24bit"
        case "jyeffect": return "沉浸环绕"
        case "sky": return "沉浸环绕"
        case "jymaster", "master": return "母带"
        case "atmos": return "杜比全景声"
        case "atmos_plus": return "杜比全景声 Plus"
        default: return quality ?? "未知"
        }
    }
}

/// 小圆角标签。
private struct Pill: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }
}
