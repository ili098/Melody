import SwiftUI

@MainActor
final class LxUpdateCenter: ObservableObject {
    static let shared = LxUpdateCenter()

    enum Presentation { case manual, auto }

    @Published var pendingSettings: LxPendingUpdate?
    @Published var pendingGlobal: LxPendingUpdate?

    private var sessionModes: [String: Presentation] = [:]

    func beginCheckSession(scriptID: String, mode: Presentation) {
        sessionModes[scriptID] = mode
    }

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

    func present(_ item: LxPendingUpdate, mode: Presentation) {
        switch mode {
        case .manual: pendingSettings = item
        case .auto: pendingGlobal = item
        }
    }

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
