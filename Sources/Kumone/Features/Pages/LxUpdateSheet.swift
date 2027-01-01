import SwiftUI

struct LxScriptUpdateReport {
    let scriptID: String
    let scriptName: String
    let log: String
    let updateURL: String?
}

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
    @State private var applying = false
    @State private var detectedVersion: String?
    @State private var detectingVersion = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var displayName: String {
        pending.scriptName
            .replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var remoteVersion: String? {
        pending.remoteVersion ?? detectedVersion
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 10) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(Theme.accent)
                    .symbolRenderingMode(.hierarchical)
                VStack(spacing: 4) {
                    Text("发现新版本")
                        .font(.system(size: 19, weight: .bold))
                    Text(displayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }

            HStack(spacing: 12) {
                versionCapsule(label: "当前版本",
                               value: pending.localVersion,
                               highlight: false)
                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                versionCapsule(label: "最新版本",
                               value: remoteVersion ?? (detectingVersion ? "获取中…" : ""),
                               highlight: true)
            }
            .padding(.vertical, 2)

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
                    .frame(maxHeight: 130)
                }
                .padding(12)
                .background(.quaternary.opacity(0.5),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Button {
                Task { await performUpdate() }
            } label: {
                HStack(spacing: 8) {
                    if applying {
                        ProgressView().controlSize(.small).tint(.white)
                    }
                    Text("更新")
                        .font(.system(size: 16, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Theme.accent, in: Capsule())
                .foregroundStyle(.white)
            }
            .buttonStyle(.pressable)
            .disabled(applying)

            if let link = pending.homepage ?? pending.updateURL.flatMap(URL.init(string:)) {
                Button {
                    openURL(link)
                } label: {
                    Text("前往查看")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
            }

            Button("取消") { dismiss() }
                .buttonStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .task { await detectRemoteVersionIfNeeded() }
    }

    private func versionCapsule(label: String, value: String, highlight: Bool) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(versionText(value))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(highlight ? Theme.accent : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minWidth: 110)
        .background(highlight ? Theme.accent.opacity(0.12) : Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func versionText(_ value: String) -> String {
        if value.isEmpty { return "未知" }
        return value.hasPrefix("v") || value.hasPrefix("V") ? value : "v\(value)"
    }

    private func detectRemoteVersionIfNeeded() async {
        guard pending.remoteVersion == nil,
              pending.raw == nil,
              let address = pending.updateURL,
              let url = URL(string: address),
              url.scheme == "http" || url.scheme == "https" else { return }
        detectingVersion = true
        defer { detectingVersion = false }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let raw = String(data: data, encoding: .utf8),
                  raw.contains("EVENT_NAMES") else { return }
            let meta = LxScript.parseMeta(raw)
            guard !meta.version.isEmpty else { return }
            detectedVersion = meta.version
        } catch { }
    }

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
