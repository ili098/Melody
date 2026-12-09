import SwiftUI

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

/// LX 音源的更新提示（底部 sheet，样式对齐应用更新提示）：
/// 新版本号、更新日志、更新 / 前往查看 / 取消。
struct LxUpdateSheet: View {
    let pending: LxPendingUpdate
    @State private var applying = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "arrow.triangle.2.circlepath")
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
                VStack(spacing: 6) {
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
                .padding(12)
                .background(.quaternary.opacity(0.5),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Button {
                Task { await performUpdate() }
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

    /// 更新动作：检测路径脚本已下载直接替换；上报路径现场下载
    /// updateUrl 校验后替换。保留启停/顺位/更新地址，引擎立即重建。
    private func performUpdate() async {
        applying = true
        defer { applying = false }
        do {
            let raw: String
            if let existing = pending.raw {
                raw = existing
            } else {
                guard let address = pending.updateURL,
                      let url = URL(string: address) else {
                    ToastCenter.shared.show("更新失败：没有可用的更新地址")
                    return
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      let text = String(data: data, encoding: .utf8),
                      text.contains("EVENT_NAMES") else {
                    ToastCenter.shared.show("更新失败：下载内容不是有效的 LX 脚本")
                    return
                }
                raw = text
            }
            let updated = try LxScriptStore.shared.replace(
                raw: raw, for: pending.scriptID)
            LxPlaybackService.shared.invalidateEngines()
            ToastCenter.shared.show("已更新：\(updated?.name ?? pending.scriptName)")
            dismiss()
        } catch {
            ToastCenter.shared.show(
                "更新失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
    }
}
