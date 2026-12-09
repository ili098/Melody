import SwiftUI

/// LX 音源更新弹窗的全局中心：
/// - 只有「手动检查」或「开启自动检查后的启动检查」允许弹出提示；
///   普通预热（引擎缓存重建等）触发的脚本自检上报一律静默。
/// - 弹窗挂在主窗口，任何界面都能看到。
@MainActor
final class LxUpdateCenter: ObservableObject {
    static let shared = LxUpdateCenter()

    /// 弹在哪里：manual = 音源页 sheet（盖在设置之上）；auto = 主窗口
    /// sheet（任何界面可见）。同一首歌只会走一个通道。
    enum Presentation { case manual, auto }

    /// 手动检查（音源页内的 sheet）
    @Published var pendingSettings: LxPendingUpdate?
    /// 启动自动检查（主窗口 sheet）
    @Published var pendingGlobal: LxPendingUpdate?

    private var sessionModes: [String: Presentation] = [:]

    func beginCheckSession(scriptID: String, mode: Presentation) {
        sessionModes[scriptID] = mode
    }

    /// 脚本上报（showUpdateAlert）：按登记的通道分发
    func handleReport(_ report: LxScriptUpdateReport) {
        guard let mode = sessionModes.removeValue(forKey: report.scriptID) else { return }
        let localVersion = LxScriptStore.shared.scripts
            .first(where: { $0.id == report.scriptID })?.version ?? ""
        let item = LxPendingUpdate(
            scriptID: report.scriptID,
            scriptName: report.scriptName,
            localVersion: localVersion,
            remoteVersion: nil,
            changelog: report.log.isEmpty ? nil : report.log,
            homepage: nil,
            updateURL: report.updateURL,
            raw: nil)
        present(item, mode: mode)
    }

    /// @updateUrl 直接比对的结果也按通道分发
    func present(_ item: LxPendingUpdate, mode: Presentation) {
        switch mode {
        case .manual: pendingSettings = item
        case .auto: pendingGlobal = item
        }
    }

    /// @updateUrl 兜底比对：拉远端脚本解析 @version，和本地比较。
    /// 返回 nil 表示「已是最新 / 无地址 / 失败」，由调用方给 toast。
    func checkViaUpdateURL(_ script: LxScript) async -> LxPendingUpdate? {
        guard let address = script.updateURL,
              let url = URL(string: address),
              url.scheme == "http" || url.scheme == "https" else { return nil }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let raw = String(data: data, encoding: .utf8),
                  raw.contains("EVENT_NAMES") else { return nil }
            let meta = LxScript.parseMeta(raw)
            // 更新地址指向其它音源时拒绝，防止误更新
            guard !meta.name.isEmpty, meta.name == script.name else { return nil }
            guard LxScript.isNewerVersion(meta.version, than: script.version) else { return nil }
            let home = meta.homepage.flatMap { URL(string: $0) }
                ?? (url.scheme == "https" ? url : nil)
            return LxPendingUpdate(
                scriptID: script.id,
                scriptName: script.name,
                localVersion: script.version,
                remoteVersion: meta.version,
                changelog: meta.changelog,
                homepage: home,
                updateURL: address,
                raw: raw)
        } catch {
            return nil
        }
    }
}
