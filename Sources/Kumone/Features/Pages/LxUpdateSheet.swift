import SwiftUI

/// LX 音源的更新提示（底部 sheet，样式对齐应用更新提示）：
/// 新版本号、更新日志、更新 / 前往查看 / 取消。
/// 检测到的新版本，供更新提示 sheet 展示。
struct LxPendingUpdate: Identifiable {
    var id: String { scriptID }
    let scriptID: String
    let scriptName: String
    let localVersion: String
    let remoteVersion: String
    let changelog: String?
    let homepage: URL?
    let raw: String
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
                Text("发现新版本 \(pending.remoteVersion)").font(.headline)
                Text("\(pending.scriptName) · 当前版本 \(pending.localVersion.isEmpty ? "未知" : pending.localVersion)")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let changelog = pending.changelog, !changelog.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("更新日志")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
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
                HStack {
                    if applying {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text("更新")
                        .font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(applying)

            if let homepage = pending.homepage {
                Button {
                    openURL(homepage)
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
