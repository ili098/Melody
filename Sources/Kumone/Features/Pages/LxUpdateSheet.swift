import SwiftUI

/// LX 音源的更新提示（底部 sheet，样式对齐应用更新提示）：
/// 新版本号、更新日志、更新 / 前往查看 / 取消。
/// 脚本运行时上报的更新提示（lx 标准 showUpdateAlert）。
struct LxScriptUpdateReport {
    let scriptID: String
    let scriptName: String
    let log: String
    let updateURL: String?
}

/// 检测到的新版本，供更新提示 sheet 展示。
/// `remoteVersion`/`raw` 为 nil 表示来自脚本上报（远端版本未知、脚本未下载）。
struct LxPendingUpdate: Identifiable {
    var id: String { scriptID }
    let scriptID: String
    let scriptName: String
    let localVersion: String
    let remoteVersion: String?
    let changelog: String?
    let homepage: URL?
    let updateURL: String?
    let raw: String?
}

struct LxUpdateSheet: View {
    let pending: LxPendingUpdate
    let applying: Bool
    let onApply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(Theme.accent)
            VStack(spacing: 4) {
                if let remote = pending.remoteVersion {
                    Text("发现新版本 \(remote)").font(.headline)
                } else {
                    Text("发现新版本").font(.headline)
                }
                Text("\(pending.scriptName) · 当前版本 \(pending.localVersion.isEmpty ? "未知" : pending.localVersion)")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let changelog = pending.changelog, !changelog.isEmpty {
                VStack(alignment: .center, spacing: 6) {
                    Text("更新日志")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    ScrollView {
                        Text(changelog)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Button {
                onApply()
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    if applying {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    Text("更新")
                        .font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.accent, in: Capsule())
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(applying)

            // 「前往查看」：优先脚本头部 @homepage，缺省打开更新链接
            if let link = pending.homepage ?? pending.updateURL.flatMap(URL.init(string:)) {
                Button {
                    openURL(link)
                } label: {
                    Text("前往查看")
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
            }

            Button("取消") { dismiss() }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }
}
