#if os(iOS)
import Foundation
import UIKit

/// 一键生成播放诊断文本（中文）。
///
/// 目标很直接：用户把这段发回来，就能看出卡在取链的哪一步——当前歌曲是不是
/// 被误标成云盘、官方接口回了什么、每个脚本试了哪个档位、最后失败在哪一层。
/// 入口在「设置 → 播放诊断」，复制即可。
@MainActor
enum PlaybackDiagnosticsExport {

    static func makeReport() -> String {
        let player = PlayerService.shared
        let lx = LxPlaybackService.shared
        let store = LxScriptStore.shared
        store.load()
        let report = PlaybackDiagnostics.shared.report

        var out: [String] = []
        out.append("Kumone 播放诊断")
        out.append(String(repeating: "=", count: 38))
        out.append("版本：\(appVersion)")
        out.append("系统：\(UIDevice.current.systemName) \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
        out.append("时间：\(Self.timestamp.string(from: Date()))")
        out.append("网络：\(NetworkDescription.current)")

        // MARK: 当前歌曲
        out.append("")
        out.append("## 当前歌曲")
        if let track = player.currentTrack {
            out.append("歌名：\(track.name)")
            out.append("歌手：\(track.artistNames)")
            out.append("专辑：\(track.album.name)（专辑 ID \(track.album.id)）")
            out.append("歌曲 ID：\(track.id)")
            out.append("时长：\(track.durationMS) 毫秒")
            out.append("云盘标记：\(track.isCloud ? "是（走官方音源）" : "否（走 LX 脚本）")")
            out.append("付费类型：\(track.fee)")
            out.append("MV ID：\(track.mvID)")
            out.append("无版权标记：\(track.noCopyright ? "是" : "否")")
            if let p = track.embeddedPrivilege {
                out.append("内嵌权限：fee=\(p.fee.map(String.init) ?? "-") pl=\(p.pl.map(String.init) ?? "-") st=\(p.st.map(String.init) ?? "-") maxbr=\(p.maxbr.map(String.init) ?? "-")")
            } else {
                out.append("内嵌权限：接口未提供")
            }
        } else {
            out.append("（当前没有播放中的歌曲）")
        }

        // MARK: 播放状态
        out.append("")
        out.append("## 播放状态")
        out.append("播放意图：\(player.isPlaying ? "播放" : "暂停")")
        out.append("缓冲中：\(player.isBuffering ? "是" : "否")")
        out.append("进度：\(fmt(player.progress)) / \(fmt(player.duration)) 秒")
        out.append("实际音质：\(player.servedQuality ?? "未知")")
        out.append("是否试听：\(player.isTrial ? "是（只拿到 30 秒）" : "否")")
        out.append("最近一次失败：\(player.lastResolveFailure ?? "无")")

        // MARK: 播放报告
        out.append("")
        out.append("## 播放报告")
        if let report {
            let sameTrack = report.trackID == player.currentTrack?.id
            out.append("报告歌曲 ID：\(report.trackID)（\(sameTrack ? "与当前一致" : "与当前不一致，是上一首的")）")
            out.append("解析阶段：\(phaseText(report.phase))")
            out.append("来源：\(routeText(report.route))")
            out.append("脚本：\(report.scriptName ?? "无")")
            out.append("请求音质：\(report.requestedQuality)　实际音质：\(report.servedQuality ?? "未知")")
            out.append("格式：\(report.format ?? "未知")")
            out.append("码率：\(report.bitrate.map { "\($0) kbps" } ?? "未知")")
            out.append("文件大小：\(report.byteSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "未知")")
            out.append("来源主机：\(report.host ?? "未知")")
            if let failure = report.failure {
                out.append("失败原因：\(failure)")
            }
            if let fallback = report.fallbackReason {
                out.append("回退说明：\(fallback)")
            }
            if report.attempts.isEmpty {
                out.append("尝试记录：0 次（一次请求都没有发出去）")
            } else {
                out.append("尝试记录：\(report.attempts.count) 次")
                for (i, attempt) in report.attempts.enumerated() {
                    let who = attempt.script ?? "官方接口"
                    let result = attempt.error.map { "失败 · \($0)" } ?? "成功"
                    out.append("  \(i + 1). \(who)｜\(attempt.quality)｜\(result)")
                }
            }
        } else {
            out.append("（没有报告）")
        }

        // MARK: 音源
        out.append("")
        out.append("## 音源")
        let scripts = store.enabledScripts
        out.append("已启用脚本：\(scripts.count) 个")
        for (i, script) in scripts.enumerated() {
            out.append("  \(i + 1). \(script.name)　v\(script.version)")
        }
        out.append("最近使用脚本：\(lx.lastUsedScriptName ?? "无")")
        out.append("最近使用音质：\(lx.lastUsedQuality ?? "无")")
        out.append("取链层最后错误：\(lx.lastError ?? "无")")
        out.append("是否有可用音源：\(lx.hasEnabledScript ? "是" : "否")")

        // MARK: 偏好
        out.append("")
        out.append("## 播放偏好")
        out.append("设置音质：\(SettingsManager.shared.audioQuality.rawValue)")
        out.append("音频缓存：\(SettingsManager.shared.enableAudioCache ? "开" : "关")")
        out.append("预解析下一首：\(SettingsManager.shared.preloadsNextTrack ? "开" : "关")")
        out.append("第三方换源：\(SettingsManager.shared.canResolveUnblockedTracks ? "开" : "关")")

        out.append("")
        out.append("—— 以上全部内容发回即可定位问题 ——")
        return out.joined(separator: "\n")
    }

    private static let timestamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static func fmt(_ value: TimeInterval) -> String {
        guard value.isFinite else { return "∞" }
        return String(format: "%.1f", value)
    }

    private static func phaseText(_ phase: PlaybackDiagnostics.Report.Phase) -> String {
        switch phase {
        case .resolving: return "解析中"
        case .resolved: return "已拿到地址"
        case .failed: return "解析失败"
        }
    }

    private static func routeText(_ route: PlaybackDiagnostics.Route) -> String {
        switch route {
        case .official: return "官方音源"
        case .cloud: return "云盘"
        case .lx: return "LX 脚本"
        case .cache: return "本地缓存"
        case .download: return "已下载到本机"
        }
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short)（构建 \($0)）" } ?? short
    }
}

/// 网络状态的一行摘要。
@MainActor
private enum NetworkDescription {
    static var current: String {
        let state = DownloadManager.shared.network
        if !state.isKnown { return "未知" }
        if !state.connected { return "不可达" }
        if state.expensive { return "蜂窝网络（计费）" }
        if state.constrained { return "低数据模式" }
        return "Wi-Fi / 有线"
    }
}
#endif
