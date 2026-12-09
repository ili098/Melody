import SwiftUI

/// LX 音源更新弹窗的全局中心：
/// - 只有「手动检查」或「开启自动检查后的启动检查」允许弹出提示；
///   普通预热（引擎缓存重建等）触发的脚本自检上报一律静默。
/// - 弹窗挂在主窗口，任何界面都能看到。
@MainActor
final class LxUpdateCenter: ObservableObject {
    static let shared = LxUpdateCenter()

    @Published var pending: LxPendingUpdate?
    /// 允许弹提示的音源（进入检查会话时登记）
    private var allowedScriptIDs: Set<String> = []

    func beginCheckSession(scriptID: String) {
        allowedScriptIDs.insert(scriptID)
    }

    func handleReport(_ report: LxScriptUpdateReport) {
        guard allowedScriptIDs.contains(report.scriptID) else { return }
        allowedScriptIDs.remove(report.scriptID)
        let localVersion = LxScriptStore.shared.scripts
            .first(where: { $0.id == report.scriptID })?.version ?? ""
        pending = LxPendingUpdate(
            scriptID: report.scriptID,
            scriptName: report.scriptName,
            localVersion: localVersion,
            remoteVersion: nil,
            changelog: report.log.isEmpty ? nil : report.log,
            homepage: nil,
            updateURL: report.updateURL,
            raw: nil)
    }
}
